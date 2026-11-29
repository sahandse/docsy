"""Configure a generated Flutter Android scaffold without storing credentials in Git."""
from pathlib import Path
import base64
import os
import re

root = Path(__file__).resolve().parents[1]
gradle = root / 'android/app/build.gradle.kts'
source = gradle.read_text()
source = re.sub(r'compileSdk = .*', 'compileSdk = 36', source)
source = re.sub(r'minSdk = .*', 'minSdk = 29', source)
variables = ['DOCSY_KEYSTORE_BASE64', 'DOCSY_STORE_PASSWORD', 'DOCSY_KEY_ALIAS', 'DOCSY_KEY_PASSWORD']
values = [os.environ.get(name, '') for name in variables]
if any(values) and not all(values):
    raise SystemExit('Release signing configuration is incomplete; refusing a misleading signed build.')
if all(values):
    key = root / '.dart_tool/release-signing.jks'
    key.parent.mkdir(parents=True, exist_ok=True)
    key.write_bytes(base64.b64decode(values[0], validate=True))
    key.chmod(0o600)
    signing = '''
    signingConfigs {
        create("docsyRelease") {
            storeFile = file("../../.dart_tool/release-signing.jks")
            storePassword = System.getenv("DOCSY_STORE_PASSWORD")
            keyAlias = System.getenv("DOCSY_KEY_ALIAS")
            keyPassword = System.getenv("DOCSY_KEY_PASSWORD")
        }
    }
'''
    source = source.replace('    buildTypes {', signing + '\n    buildTypes {')
    source = source.replace('signingConfigs.getByName("debug")', 'signingConfigs.getByName("docsyRelease")')
    print('Production signing configured.')
else:
    print('No production signing configured: outputs are development-signed candidates.')
gradle.write_text(source)
manifest = root / 'android/app/src/main/AndroidManifest.xml'
text = manifest.read_text()
if 'android:allowBackup=' not in text:
    text = text.replace('<application', '<application android:allowBackup="false"', 1)
manifest.write_text(text)
