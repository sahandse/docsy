"""Sign downloaded CI candidates locally; credentials never enter the repository."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import zipfile


def run(command, env=None):
    result = subprocess.run(command, env=env, check=True, capture_output=True, text=True)
    return result.stdout


def signature_entry(name):
    if not name.startswith('META-INF/') or '/' in name[len('META-INF/'):]:
        return False
    leaf = name.split('/')[-1].upper()
    return leaf == 'MANIFEST.MF' or leaf.endswith(('.SF', '.RSA', '.DSA', '.EC'))


def payload(path):
    with zipfile.ZipFile(path) as archive:
        return {item.filename: hashlib.sha256(archive.read(item)).hexdigest()
                for item in archive.infolist() if not item.is_dir() and not signature_entry(item.filename)}


def verify_elf_alignment(apk):
    libraries = []
    with zipfile.ZipFile(apk) as archive:
        for name in archive.namelist():
            if not name.endswith('.so'):
                continue
            data = archive.read(name)
            if data[:4] != b'\x7fELF' or data[4] != 2 or data[5] != 1:
                raise ValueError(f'Unsupported ELF file: {name}')
            offset = struct.unpack_from('<Q', data, 32)[0]
            entry_size, count = struct.unpack_from('<HH', data, 54)
            for index in range(count):
                at = offset + index * entry_size
                if struct.unpack_from('<I', data, at)[0] == 1:
                    align = struct.unpack_from('<Q', data, at + 48)[0]
                    if align < 16384:
                        raise ValueError(f'ELF does not support 16 KiB pages: {name}')
            libraries.append(name)
    return libraries


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for flag in ['apk', 'aab', 'keystore', 'credentials', 'tools', 'output-dir']:
        parser.add_argument('--' + flag, required=True, type=Path)
    parser.add_argument('--version', default='0.2.0+2')
    args = parser.parse_args()
    if not re.fullmatch(r'[A-Za-z0-9.+_-]+', args.version):
        raise ValueError('Invalid version name')
    credentials = json.loads(args.credentials.read_text())
    env = os.environ.copy()
    env['DOCSY_SIGN_PASS'] = credentials['storePassword']
    env['DOCSY_KEY_PASS'] = credentials['keyPassword']
    args.output_dir.mkdir(parents=True, exist_ok=True)
    zipalign = args.tools / 'zipalign'
    zipalign.chmod(0o755)
    aligned = args.output_dir / 'aligned.apk'
    apk = args.output_dir / f'Docsy-{args.version}-release.apk'
    aab = args.output_dir / f'Docsy-{args.version}-release.aab'
    unsigned_bundle = args.output_dir / 'unsigned.aab'
    run([str(zipalign), '-P', '16', '-f', '4', str(args.apk), str(aligned)])
    signer = ['java', '-jar', str(args.tools / 'apksigner.jar')]
    run(signer + ['sign', '--ks', str(args.keystore), '--ks-key-alias', credentials['alias'],
                 '--ks-pass', 'env:DOCSY_SIGN_PASS', '--key-pass', 'env:DOCSY_KEY_PASS',
                 '--v4-signing-enabled', 'false', '--out', str(apk), str(aligned)], env)
    report = run(signer + ['verify', '--verbose', '--print-certs', str(apk)])
    digest = re.search(r'Signer #1 certificate SHA-256 digest: ([0-9a-fA-F]+)', report)
    if not digest:
        raise ValueError('APK certificate verification failed')
    run([str(zipalign), '-c', '-P', '16', '4', str(apk)])
    libraries = verify_elf_alignment(apk)
    with zipfile.ZipFile(args.aab) as source, zipfile.ZipFile(unsigned_bundle, 'w') as target:
        for item in source.infolist():
            if not signature_entry(item.filename):
                target.writestr(item, source.read(item))
    run(['jarsigner', '-keystore', str(args.keystore), '-storepass:env', 'DOCSY_SIGN_PASS',
         '-keypass:env', 'DOCSY_KEY_PASS', '-signedjar', str(aab), str(unsigned_bundle),
         credentials['alias']], env)
    bundle_report = run(['jarsigner', '-verify', str(aab)])
    if 'jar verified.' not in bundle_report:
        raise ValueError('AAB signature verification failed')
    # Compare both signers against the retained key's actual DER certificate.
    cert = subprocess.run(['keytool', '-exportcert', '-keystore', str(args.keystore),
        '-alias', credentials['alias'], '-storepass:env', 'DOCSY_SIGN_PASS'],
        env=env, check=True, capture_output=True).stdout
    cert_hash = hashlib.sha256(cert).hexdigest()
    if cert_hash != digest.group(1).lower():
        raise ValueError('Unexpected APK certificate')
    bundle_cert = run(['keytool', '-printcert', '-jarfile', str(aab)])
    if cert_hash.upper() not in bundle_cert.replace(':', ''):
        raise ValueError('AAB uses a different certificate')
    if payload(args.apk) != payload(apk) or payload(args.aab) != payload(aab):
        raise ValueError('Signing changed an application payload')
    results = {'certificateSha256': cert_hash, 'apkSignatureVerified': True,
               'aabSignatureVerified': True, 'identicalCertificate': True,
               'originalPayloadsUnchanged': True, 'apkZipAlignment16KiBVerified': True,
               'nativeLibraries': libraries, 'published': False,
               'files': [{'name': f.name, 'bytes': f.stat().st_size,
                          'sha256': hashlib.sha256(f.read_bytes()).hexdigest()} for f in [apk, aab]]}
    (args.output_dir / 'Docsy-signing-verification.json').write_text(json.dumps(results, indent=2))
    (args.output_dir / 'Docsy-SHA256SUMS.txt').write_text(''.join(
        f"{item['sha256']}  {item['name']}\n" for item in results['files']))
    aligned.unlink()
    unsigned_bundle.unlink()
    print(json.dumps(results, indent=2))


if __name__ == '__main__':
    main()
