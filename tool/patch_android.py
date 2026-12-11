import re, pathlib

# ===== AndroidManifest =====
m = pathlib.Path('android/app/src/main/AndroidManifest.xml')
s = m.read_text(encoding='utf-8')
perms = ('    <uses-permission android:name="android.permission.INTERNET"/>\n'
         '    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES"/>\n')
if 'REQUEST_INSTALL_PACKAGES' not in s:
    s = re.sub(r'(<manifest[^>]*>)', r'\1\n' + perms, s, count=1)
s = re.sub(r'android:label="[^"]*"', 'android:label="مكاسبي"', s, count=1)
view_q = ('        <intent>\n'
          '            <action android:name="android.intent.action.VIEW"/>\n'
          '            <data android:scheme="https"/>\n'
          '        </intent>\n'
          '        <intent>\n'
          '            <action android:name="android.intent.action.VIEW"/>\n'
          '            <data android:scheme="http"/>\n'
          '        </intent>\n')
if '</queries>' in s:
    s = s.replace('</queries>', view_q + '    </queries>', 1)
else:
    s = s.replace('</manifest>', '    <queries>\n' + view_q + '    </queries>\n</manifest>', 1)
if 'usesCleartextTraffic' not in s:
    s = s.replace('<application', '<application\n        android:usesCleartextTraffic="true"', 1)
m.write_text(s, encoding='utf-8')

# ===== Signing =====
pw = 'makasbi2026'
kts = pathlib.Path('android/app/build.gradle.kts')
grv = pathlib.Path('android/app/build.gradle')
if kts.exists():
    g = kts.read_text()
    block = ('    signingConfigs {\n        create("release") {\n'
             f'            storeFile = file("upload.jks")\n            storePassword = "{pw}"\n'
             f'            keyAlias = "upload"\n            keyPassword = "{pw}"\n        }}\n    }}\n\n')
    g = g.replace('    buildTypes {', block + '    buildTypes {', 1)
    g = g.replace('signingConfig = signingConfigs.getByName("debug")', 'signingConfig = signingConfigs.getByName("release")')
    kts.write_text(g)
else:
    g = grv.read_text()
    block = ('    signingConfigs {\n        release {\n'
             f'            storeFile file("upload.jks")\n            storePassword "{pw}"\n'
             f'            keyAlias "upload"\n            keyPassword "{pw}"\n        }}\n    }}\n\n')
    g = g.replace('    buildTypes {', block + '    buildTypes {', 1)
    g = g.replace('signingConfig = signingConfigs.debug', 'signingConfig = signingConfigs.release')
    g = g.replace('signingConfig signingConfigs.debug', 'signingConfig signingConfigs.release')
    grv.write_text(g)
print('patched OK')
