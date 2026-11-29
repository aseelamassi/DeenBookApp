$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
flutter pub get
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
flutter build appbundle --release --dart-define=PLAY_CONSUMPTION_ONLY=true
exit $LASTEXITCODE
