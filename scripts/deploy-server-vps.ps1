# Full prod deploy: pack -> scp -> extract -> npm -> pm2 reload -> health wait -> curl check
# Run from repo root: .\scripts\deploy-server-vps.ps1
param(
  [string]$SshHost = 'root@168.113.158.82',
  [string]$RemoteDir = '/var/www/www-root/data/www/157-22-173-7.sslip.io',
  [string]$Pm2Name = 'import-service',
  [string]$CheckUrl = 'https://app.import-service.su/admin/'
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

& "$PSScriptRoot\pack-server-update.ps1"
$tgz = Join-Path $RepoRoot 'import_service_server\import-service-update.tgz'
$remoteTgz = '/tmp/import-service-update.tgz'

Write-Host "SCP -> ${SshHost}:${remoteTgz}" -ForegroundColor Cyan
& scp -o BatchMode=yes $tgz "${SshHost}:${remoteTgz}"

# reload мягче restart; ждём 200 на :3000 (nginx retry тоже сглаживает краткий простой).
$remoteCmd = "set -e && cd '$RemoteDir' && tar -xzf '$remoteTgz' && npm install --omit=dev && (pm2 reload '$Pm2Name' --update-env || pm2 restart '$Pm2Name' --update-env) && ok=0 && for i in `$(seq 1 25); do code=`$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 5 'http://127.0.0.1:3000/admin/' || true); if [ `"`$code`" = '200' ]; then ok=1; break; fi; sleep 1; done && [ `"`$ok`" = '1' ] && curl -sS -o /dev/null -w 'admin_http=%{http_code} content_type=%{content_type}\n' '$CheckUrl'"

Write-Host "SSH deploy on $SshHost" -ForegroundColor Cyan
& ssh -o BatchMode=yes $SshHost $remoteCmd

Write-Host "Security check (секреты не должны отдаваться наружу):" -ForegroundColor Cyan
$ip = ($SshHost -split '@')[-1]
$leaks = @()
foreach ($t in @(@{H=$null;S='http'},@{H='157-22-173-7.sslip.io';S='http'})) {
  foreach ($p in '/.env','/secrets/rustore_private.key','/src/config.js','/package.json','/ws-server.js') {
    $hdr = if ($t.H) { @('-H', "Host: $($t.H)") } else { @() }
    $code = & curl.exe -s -o NUL -m 8 -w '%{http_code}' @hdr "$($t.S)://$ip$p"
    if ($code -eq '200') { $leaks += "$($t.S)://$ip$p (Host=$($t.H)) -> 200" }
  }
}
if ($leaks.Count -gt 0) { Write-Error ("УТЕЧКА после деплоя:`n" + ($leaks -join "`n")) } else { Write-Host "OK: .env/secrets/src закрыты" -ForegroundColor Green }

Write-Host "Local check:" -ForegroundColor Cyan
try {
  $r = Invoke-WebRequest -Uri $CheckUrl -UseBasicParsing
  Write-Host "OK $($r.StatusCode) $($r.Headers['Content-Type'])" -ForegroundColor Green
} catch {
  Write-Error "Check failed: $($_.Exception.Message)"
}
