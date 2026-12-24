#!/usr/bin/env bash
# Dijalankan DI SERVER oleh .github/workflows/deploy.yml:  deploy.sh <image>
# Urutan: tarik image, migrasi, ganti kontainer, cek. Bila versi baru tidak
# menjawab, kontainer lama dinyalakan lagi (migrasi database TIDAK dibatalkan).
set -euo pipefail

image=$1
name=zahlungs
env_file=/srv/zahlungs/.env
uploads=/srv/zahlungs/uploads
bind=127.0.0.1:4000
url=http://127.0.0.1:4000/

if [ ! -r "$env_file" ]; then
  echo "GAGAL: $env_file tidak ada atau tidak bisa dibaca" >&2
  exit 1
fi

exists() { docker container inspect "$1" >/dev/null 2>&1; }

# 5xx dan tidak ada jawaban = belum sehat; redirect ke HTTPS dianggap sehat.
healthy() {
  local code
  code=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$url") || return 1
  [ "$code" -ge 200 ] && [ "$code" -lt 400 ]
}

# Deploy sebelumnya terputus di tengah: kontainer lama masih tersimpan.
if ! exists "$name" && exists "$name-old"; then
  docker rename "$name-old" "$name"
fi

if ! exists "$name" && curl -s -o /dev/null -m 5 "$url"; then
  echo "GAGAL: $bind sudah dipakai aplikasi lain (bukan kontainer '$name')." >&2
  echo "Hentikan dulu aplikasi itu, lalu ulangi." >&2
  exit 1
fi

run_opts=(
  --env-file "$env_file"
  -e PORT=4000
  -e UPLOADS_DIR=/app/uploads
  -v "$uploads:/app/uploads"
  # Database di server yang sama: pakai host "host.docker.internal".
  --add-host host.docker.internal:host-gateway
)

docker pull "$image"

# Kontainer lama masih melayani; bila migrasi gagal, deploy berhenti di sini.
echo "== Migrasi"
docker run --rm "${run_opts[@]}" "$image" /app/bin/migrate </dev/null

echo "== Ganti kontainer"
if exists "$name"; then
  if exists "$name-old"; then docker rm -f "$name-old" >/dev/null; fi
  docker rename "$name" "$name-old"
  docker stop -t 30 "$name-old" >/dev/null
fi

started=1
docker run -d --name "$name" --restart unless-stopped -p "$bind:4000" \
  "${run_opts[@]}" "$image" /app/bin/server </dev/null || started=0

if [ "$started" = 1 ]; then
  for _ in $(seq 1 30); do
    if healthy; then
      if exists "$name-old"; then docker rm "$name-old" >/dev/null; fi
      echo "OK: $image berjalan"
      exit 0
    fi
    sleep 2
  done
fi

echo "GAGAL: versi baru tidak menjawab. Log terakhir:" >&2
docker logs --tail 50 "$name" >&2 || true
docker rm -f "$name" >/dev/null 2>&1 || true
if exists "$name-old"; then
  docker rename "$name-old" "$name"
  docker start "$name" >/dev/null
  echo "Versi lama dinyalakan lagi." >&2
fi
exit 1
