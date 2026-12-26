"""Run once per new source delivery. Requires Python 3 and zip."""
from pathlib import Path
import re
import subprocess

root = Path(__file__).resolve().parent
gradle = root / 'Android/app/build.gradle'
project = root / 'iOS/iTamas.xcodeproj/project.pbxproj'
code = re.search(r'versionCode (\d+)', gradle.read_text())[1]
version = re.search(r"versionName '([0-9.]+)'", gradle.read_text())[1]
prefix, patch = version.rsplit('.', 1)
new = str(int(code) + 1)
release = prefix + '.' + str(int(patch) + 1)
archive = root.parent / f'iTamas-v{new}-{release}-Source.zip'
if archive.exists():
    raise FileExistsError(archive)
files = [gradle, project, root / 'iOS/iTamas/RemoteRelayController.swift',
         root / 'Android/app/src/main/java/com/itamas/RemoteRelayClient.java',
         *sorted((root / '.github/workflows').glob('*.yml'))]
changes = {}
for path in files:
    data = path.read_text()
    if version not in data:
        raise ValueError(f'Check release version in {path}')
    for label in ('CURRENT_PROJECT_VERSION = ', 'versionCode ', 'build'):
        data = data.replace(label + code, label + new)
    changes[path] = data.replace(version, release)
for path, data in changes.items():
    path.write_text(data)
subprocess.run(['zip', '-qr', str(archive), '.', '-x', '.git/*', '*/.gradle/*',
                '*/build/*', '*.zip', '*.ipa', '*.apk', 'local.properties',
                '*/local.properties', '*.keystore', '*.jks', '.env'], cwd=root, check=True)
print(archive)
