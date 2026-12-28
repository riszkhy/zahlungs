# Deployment — Zahlungs POS

Panduan menyiapkan dan menjalankan aplikasi di production. Aplikasi dirilis
sebagai **OTP release** (bukan `mix phx.server`), dengan konfigurasi runtime
sepenuhnya lewat **environment variables** (`config/runtime.exs`).

## 1. Environment variables

| Variable               | Wajib | Contoh / default                          | Keterangan                                              |
| ---------------------- | :---: | ----------------------------------------- | ------------------------------------------------------- |
| `DATABASE_URL`         |  ✅   | `ecto://user:pass@host:3306/zahlungs`     | Koneksi MySQL/MariaDB (adapter `myxql`)                 |
| `SECRET_KEY_BASE`      |  ✅   | hasil `mix phx.gen.secret`                | Kunci tanda tangan cookie/sesi — **jangan** di-commit, dan jangan diganti sembarangan (bagian 8 dan 10) |
| `PHX_HOST`             |  ⚠️   | `pos.tokosaya.id` (default `localhost`)   | Host publik untuk URL yang digenerate (email, redirect) |
| `PORT`                 |       | `4000`                                    | Port HTTP yang di-bind                                  |
| `POOL_SIZE`            |       | `10`                                      | Ukuran pool koneksi DB                                  |
| `UTC_OFFSET_HOURS`     |       | `7` (WIB; `8` WITA, `9` WIT)              | Zona waktu toko: menentukan awal "hari ini" di laporan dan jam yang ditampilkan |
| `MAIL_FROM`            |       | `kasir@tokosaya.id`                       | Alamat pengirim email akun (hanya berguna bila mailer sudah dikonfigurasi) |
| `FORCE_SSL`            |       | `true` / `1` (default off)                | Redirect HTTP→HTTPS + HSTS; **hanya** jika di belakang reverse proxy TLS (trust `x-forwarded-proto`) |
| `TRUSTED_PROXIES`      |       | `127.0.0.1` (dipisah koma)                | Alamat reverse proxy yang `X-Forwarded-For`-nya dipercaya; wajib bila callback PPOB (SBI) lewat proxy, dan bila aplikasi di belakang proxy (tanpanya batas pesanan meja, login, pendaftaran, dan reset password dihitung per proxy: orang luar bisa membuat email tertentu tidak bisa login selama 15 menit) |
| `DATABASE_SSL`         |       | `true` / `1` (default off)                | TLS ke database (managed MariaDB)                       |
| `HTTPS_PORT`           |       | `4001`                                    | Aktifkan listener HTTPS di app sendiri (LAN tanpa proxy) — perlu cert + key |
| `SSL_CERT_PATH`        |       | `/app/priv/cert/selfsigned.pem`           | Path absolut sertifikat (wajib bila `HTTPS_PORT` diset) |
| `SSL_KEY_PATH`         |       | `/app/priv/cert/selfsigned_key.pem`       | Path absolut private key                                |
| `UPLOADS_DIR`          |  ⚠️   | `/app/uploads` (Docker), `/srv/zahlungs/uploads` | Folder foto produk dan bukti transfer yang diunggah. Harus **di luar** folder rilis dan **dipertahankan** (volume Docker) serta ikut **backup** — lihat bagian "Foto produk" di bawah |
| `S3_ENDPOINT`          |       | `https://` + alamat dari panel penyedia   | Simpan foto dan bukti transfer di object storage (S3); tanpa nama bucket. Lihat "Gambar di object storage" di bawah |
| `S3_BUCKET`            |       | `zahlungs-gambar`                         | Nama bucket, harus **privat**                           |
| `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY` | | —                         | Kunci dari panel penyedia. Keempat variabel S3 diisi semua atau tidak sama sekali |
| `S3_REGION`            |       | `us-east-1` (bawaan)                      | Hanya bila penyedia memintanya                          |
| `SEED_ADMIN_EMAIL`     |       | `owner@tokosaya.id`                       | Dipakai `Release.seed` — tanpa ini admin TIDAK dibuat   |
| `SEED_ADMIN_PASSWORD`  |       | (min 12 karakter)                         | Password admin awal                                     |
| `SEED_ADMIN_NAME`      |       | `Administrator`                           | Nama tampilan admin                                     |
| `SEED_CASHIER_EMAIL`   |       | —                                         | Opsional: kasir awal                                    |
| `SEED_CASHIER_PASSWORD`|       | —                                         | Opsional                                                |
| `SEED_CASHIER_NAME`    |       | `Kasir`                                   | Opsional                                                |

Catatan seeds: di **prod**, seeds hanya membuat akun bila env `SEED_*` diisi,
dan **tidak pernah** memasukkan katalog contoh. Password lemah dev
(`adminpassword123`) hanya berlaku di dev/test.

## 2. Opsi A — Docker (disarankan)

```bash
# Build image (multi-stage; hasil akhir Debian slim + release, non-root)
docker build -t zahlungs .

# Jalankan (migrasi jalan otomatis sebelum server start)
docker run -d --name zahlungs -p 4000:4000 \
  -e DATABASE_URL="ecto://user:pass@dbhost:3306/zahlungs" \
  -e SECRET_KEY_BASE="$(mix phx.gen.secret)" \
  -e PHX_HOST="pos.tokosaya.id" \
  -e FORCE_SSL=true \
  -e UPLOADS_DIR=/app/uploads \
  -v /srv/zahlungs/uploads:/app/uploads \
  zahlungs

# Seed admin pertama (sekali saja)
docker exec \
  -e SEED_ADMIN_EMAIL=owner@tokosaya.id \
  -e SEED_ADMIN_PASSWORD='GantiDenganYangKuat!' \
  zahlungs /app/bin/seed
```

**Foto produk.** Foto yang diunggah di form produk disimpan di `UPLOADS_DIR`.
Tanpa volume (`-v`), foto **hilang** setiap kali kontainer diganti (deploy
ulang). Kontainer berjalan sebagai user `nobody`, jadi folder di host harus
bisa ditulis olehnya:

```bash
sudo mkdir -p /srv/zahlungs/uploads
sudo chown 65534:65534 /srv/zahlungs/uploads   # nobody
```

Folder yang sama menyimpan **bukti transfer** pengajuan isi saldo
(`topup_proofs/`): catatan keuangan berisi nama dan nomor rekening. Masukkan ke
backup, dan **jangan** sajikan `UPLOADS_DIR` langsung lewat nginx/caddy; hanya
aplikasi yang boleh membukanya. Reverse proxy harus menerima unggahan 2 MB.

**Gambar di object storage (S3).** Dengan variabel `S3_*`, foto produk dan bukti
transfer disimpan di bucket privat (misalnya IDCloudHost), dan `UPLOADS_DIR`
hanya menyimpan salinannya. Gambar tetap dibuka lewat aplikasi: alamatnya tidak
berubah, dan bukti transfer tetap butuh login. Urutannya:

1. Buat **satu bucket privat** dan kuncinya di panel penyedia. Bila kunci bisa
   dibatasi, batasi ke bucket itu saja.
2. Isi variabel `S3_*` di file env server.
3. Periksa bucketnya. Perintah ini menulis, membaca, lalu menghapus satu file
   kecil, dan gagal bila bucketnya ternyata publik:

   ```bash
   bin/zahlungs eval "Release.check_uploads"
   ```

   Variabel env harus terbaca oleh perintah itu. Untuk layanan systemd dengan
   `EnvironmentFile`:

   ```bash
   sudo systemd-run --pipe --wait -p User=<user layanan> \
     -p EnvironmentFile=<file env> \
     <folder rilis>/bin/zahlungs eval "Release.check_uploads"
   ```

   Di Docker, dengan env yang sama seperti kontainer aplikasinya dan **volume
   gambarnya** (tanpa volume, langkah 5 tidak menemukan apa pun):

   ```bash
   docker run --rm --env-file <file env> \
     -e UPLOADS_DIR=/app/uploads -v /srv/zahlungs/uploads:/app/uploads \
     zahlungs /app/bin/zahlungs eval "Release.check_uploads"
   ```
4. Nyalakan ulang aplikasi. Gambar baru langsung masuk ke S3.
5. Salin gambar lama dengan cara yang sama, memakai
   `"Release.copy_uploads"`. Bisa diulang, dan tidak menghapus apa pun di disk.
   Hasilnya menyebut foldernya, lalu jumlah foto produk dan bukti transfer.

Yang perlu diingat:

- Bila hanya sebagian variabel yang diisi, aplikasi **tidak mau menyala** dan
  menyebut variabel yang kurang.
- `SignatureDoesNotMatch` berarti secret key atau `S3_REGION` salah;
  `InvalidAccessKeyId` berarti access key salah; `NoSuchBucket` berarti nama
  bucket atau endpoint salah; `RequestTimeTooSkewed` berarti jam server salah.
- Saat S3 tidak menjawab, foto baru ditolak ("Foto belum bisa disimpan. Coba
  lagi."), dan gambar yang sudah ada di disk tetap tampil.
- **Jangan mematikan S3 begitu saja.** Tanpa variabelnya, gambar yang tidak ada
  di disk server itu tidak tampil.
- Isi `UPLOADS_DIR` boleh dikosongkan, karena gambar diambil lagi dari S3 saat
  dibuka, tetapi hanya setelah langkah 5 selesai dengan 0 gagal **dan** jumlah
  "disalin" + "sudah ada" untuk tiap jenis sama dengan jumlah filenya di disk
  (`find <UPLOADS_DIR>/topup_proofs -type f | wc -l`, begitu juga `products`).

Perintah di dalam kontainer: `/app/bin/server` (start), `/app/bin/migrate`,
`/app/bin/seed`. Untuk pemisahan ketat, jalankan `bin/migrate` sebagai langkah
deploy terpisah dan ganti `CMD` menjadi `bin/server` saja.

## 3. Opsi B — Release langsung di server (Linux)

```bash
export MIX_ENV=prod DATABASE_URL=... SECRET_KEY_BASE=... PHX_HOST=...

./build.sh                      # deps → compile → assets.deploy → release → migrate
_build/prod/rel/zahlungs/bin/zahlungs daemon    # atau: bin/server (foreground)

# Utilitas
_build/prod/rel/zahlungs/bin/zahlungs eval "Release.migrate"
_build/prod/rel/zahlungs/bin/zahlungs eval "Release.seed"
_build/prod/rel/zahlungs/bin/zahlungs eval "Release.rollback(Zahlungs.Repo, VERSI)"
_build/prod/rel/zahlungs/bin/zahlungs remote   # IEx ke node berjalan
```

Foto produk: set `UPLOADS_DIR` ke folder tetap di luar `_build/` (mis.
`/srv/zahlungs/uploads`, bisa ditulis oleh user yang menjalankan aplikasi),
supaya tidak terhapus saat build ulang, dan masukkan ke backup.

Prasyarat build: Elixir 1.18 / OTP 27, Node.js + `npm install --prefix assets`
(untuk alpinejs/daisyui/topbar yang dibundel esbuild/tailwind).

## 4. Reverse proxy & HTTPS

Terminasi TLS di reverse proxy (nginx/caddy/traefik), teruskan ke `PORT`
aplikasi. Set `FORCE_SSL=true` agar HTTP diredirect dan HSTS aktif — aplikasi
mempercayai header `x-forwarded-proto` dari proxy.

**Penting untuk POS ini:** fitur **scan barcode via kamera HP** membutuhkan
*secure context* — browser hanya mengizinkan `getUserMedia`/`BarcodeDetector`
lewat **HTTPS** (atau `localhost`). Lewat HTTP biasa ke IP LAN, kamera **tidak
akan menyala** (scanner fisik/keyboard-wedge tetap jalan). Jadi di production
kamera hanya berfungsi jika app diakses via HTTPS. Ada dua cara:

**Cara 1 — Reverse proxy TLS (deploy internet, domain publik).**
Terminasi TLS di proxy, set `FORCE_SSL=true`. Contoh Caddy (auto Let's Encrypt):

```
pos.tokosaya.id {
    reverse_proxy localhost:4000
}
```

**Cara 2 — HTTPS langsung dari app (LAN, tanpa proxy — kasus umum warung).**
Release bisa menyajikan HTTPS sendiri. Buat sertifikat self-signed lalu set env
`HTTPS_PORT` + `SSL_CERT_PATH` + `SSL_KEY_PATH`:

```bash
# hasilkan priv/cert/selfsigned.pem & selfsigned_key.pem
mix phx.gen.cert

docker run -d --name zahlungs -p 4000:4000 -p 4001:4001 \
  -e DATABASE_URL=... -e SECRET_KEY_BASE=... -e PHX_HOST=192.168.1.10 \
  -e HTTPS_PORT=4001 \
  -e SSL_CERT_PATH=/certs/selfsigned.pem \
  -e SSL_KEY_PATH=/certs/selfsigned_key.pem \
  -v /path/to/certs:/certs:ro \
  -e UPLOADS_DIR=/app/uploads -v /srv/zahlungs/uploads:/app/uploads \
  zahlungs
```

Buka `https://<IP-LAN>:4001` di HP → terima peringatan sertifikat self-signed
sekali → kamera aktif. Jangan set `FORCE_SSL` untuk mode ini (itu untuk proxy).

## 5. Checklist go-live

- [ ] `SECRET_KEY_BASE` baru dari `mix phx.gen.secret` (jangan pakai milik dev)
- [ ] `DATABASE_URL` menunjuk DB production (bukan DB dev/test bersama!)
- [ ] `PHX_HOST` = domain sebenarnya; `FORCE_SSL=true` di belakang proxy TLS
- [ ] Migrasi jalan: `bin/migrate` (otomatis pada CMD Docker default)
- [ ] Admin pertama dibuat via `bin/seed` + env `SEED_ADMIN_*`, lalu **hapus env
      password** dari konfigurasi
- [ ] Login admin → buat akun kasir via `/admin/users` (bukan register publik)
- [ ] Smoke test: login kasir → buka shift → transaksi → tutup shift → cek
      laporan
- [ ] Backup DB terjadwal (mysqldump/managed backup) — data penjualan = uang
- [ ] `UPLOADS_DIR` diset ke folder tetap (volume Docker / folder di luar
      rilis), bisa ditulis aplikasi, dan **ikut backup terjadwal** bersama DB
      (mis. `tar czf uploads-$(date +%F).tgz /srv/zahlungs/uploads`)
- [ ] Bila memakai S3: `Release.check_uploads` berhasil dan
      `Release.copy_uploads` selesai dengan 0 gagal
- [ ] Mailer: belum ada adapter email sungguhan, jadi di production tidak ada
      email yang terkirim (reset password, konfirmasi, ganti email). Aplikasi
      tahu soal ini: saat boot muncul warning di log dan link "Forgot password?"
      di halaman login diganti "Lupa password? Hubungi admin." Admin me-reset
      password dan mengonfirmasi user dari `/admin/users`. Ganti email lewat
      halaman Profile belum bisa diselesaikan tanpa mailer. Untuk mengaktifkan
      email: tambahkan dependency adapter (mis. `{:gen_smtp, "~> 1.2"}`) dan
      konfigurasi sesuai komentar "Mailer" di `config/runtime.exs`.

## 6. Multi-toko (server pusat online)

Satu instalasi melayani semua cabang lewat internet.

- **Migrasi ke multi-toko** (`20261011090000`–`20261011090003`) membuat tabel
  `stores`, toko bawaan **"Toko Utama"** (kode `TU`), dan memindahkan semua
  kasir, shift, penjualan, dan stok yang ada ke toko itu. Ambil backup dulu dan
  coba di salinan database: migrasi ini mengubah data nyata dan DDL MySQL tidak
  transaksional.
- Setelah migrasi: login admin → `/admin/stores` → lengkapi alamat/telepon Toko
  Utama (tampil di struk), buat cabang lain, lalu tempatkan kasir lewat kolom
  **Store** di `/admin/users`. Kasir tanpa toko aktif tidak bisa login.
- Stok cabang baru mulai dari 0 untuk semua produk: pilih cabang itu di navbar,
  lalu isi stok lewat form produk.
- Kolom lama `products.stock` sengaja belum dihapus (tidak dipakai lagi);
  dihapus pada rilis berikutnya.
- **Wajib HTTPS** (`FORCE_SSL=true` di belakang reverse proxy). Selain keamanan,
  browser hanya memberi lokasi dan kamera barcode di halaman HTTPS.
- **Zona waktu per toko** diatur di form toko (WIB/WITA/WIT). `UTC_OFFSET_HOURS`
  hanya dipakai saat admin melihat "Semua toko".
- **Pembatas login:** 5 kali gagal untuk satu email dari satu alamat → ditahan
  15 menit (di memori, hilang saat restart). Di belakang proxy alamatnya adalah
  alamat proxy, jadi praktis berlaku per email.
- **Log lokasi login** disimpan 90 hari (`config :zahlungs,
  :login_log_retention_days`) dan dibersihkan otomatis tiap hari.
- **Internet toko putus = toko tidak bisa berjualan.** Siapkan prosedur manual
  (catat di kertas, input ulang setelah tersambung).
- `POOL_SIZE`: naikkan sesuai jumlah kasir yang aktif bersamaan di semua toko.

## 7. SaaS (banyak pemilik)

Rincian model dan batasannya ada di `docs/SAAS-multi-pemilik.md`.

- Migrasi `20261013090000`-`20261013090001` membuat tabel `organizations`,
  organisasi bawaan **"Organisasi Utama"** (aktif), memindahkan semua data lama
  ke sana, dan mengganti indeks unik (SKU, barcode, kategori, kode toko, kode
  invoice) menjadi per organisasi/toko. Backup dulu.
- **Super admin** (operator platform): set `SEED_PLATFORM_ADMIN_EMAIL` dan
  `SEED_PLATFORM_ADMIN_PASSWORD`, jalankan `bin/seed`, lalu hapus env
  password-nya. Akun ini hanya bisa membuka `/platform`.
- Pendaftar baru muncul berstatus "Menunggu" di `/platform/organizations` dan
  baru bisa login setelah disetujui. Penangguhan mengakhiri sesi mereka pada
  request berikutnya.
- Penagihan manual: catat "Dibayar sampai" dan catatan di halaman yang sama.
  Tidak ada penangguhan otomatis saat jatuh tempo.
- Belum ada verifikasi email pendaftar maupun reset password lewat email
  (menunggu mailer); pembatas pendaftaran adalah 5 kali per 15 menit per alamat.

## 8. Layanan PPOB lewat API

- **Jangan mengganti `SECRET_KEY_BASE`** setelah ada akun deposit mode API atau akun SBI pusat:
  kredensial penyedia dienkripsi dengan kunci turunannya. Bila terpaksa
  diganti, super admin mengisi ulang kredensial tiap akun di
  `/platform/balances/:id/deposits` dan `/platform/services/account` (Tes
  koneksi akan gagal sampai diisi ulang). Verifikasi dua langkah semua akun
  juga harus dipulihkan (bagian 10).
- **URL callback** (`https://<PHX_HOST>/api/ppob/callback/<token>`, tampil di
  form akun) harus bisa dijangkau server vendor dari internet. Di jaringan LAN
  saja callback tidak sampai; transaksi tetap selesai lewat pengecekan status
  otomatis tiap menit, hanya lebih lambat.
- Pengecek status berjalan di dalam aplikasi (tidak perlu cron). Bila server
  mati saat ada transaksi menunggu, transaksi itu dicek lagi begitu aplikasi
  hidup.
- Di produksi hanya **Smart Biller Indonesia (SBI)** yang bisa dipilih;
  "Penyedia tiruan (uji coba)" hanya ada di dev.

### Layanan pusat (satu akun SBI untuk banyak usaha)

- Akun SBI pengelola diisi di `/platform/services/account`; syarat servernya
  sama dengan di bawah (IP tetap, callback terdaftar).
- Usaha dipindahkan satu per satu di `/platform/balances/:id`. Jangan pindahkan
  usaha sungguhan sebelum SBI memastikan penjualan ulang lewat satu akun boleh.
- Setelah usaha pertama pindah, buka `/platform/services/transactions` tiap hari
  dan cocokkan kemarin di `/platform/services/reconcile`. Usaha yang saldonya
  menipis terlihat di `/platform/balances` ("Perlu diisi"). Saldo Anda sendiri di
  SBI dicek tiap 10 menit selama ada usaha aktif di layanan pusat; bila menipis,
  habis, atau tidak bisa dicek satu jam, peringatannya ada di atas semua halaman
  pengelola. Batasnya diatur di `/platform/services/account`. Peringatan hanya
  terlihat di Zahlungs, tidak dikirim ke email atau WhatsApp. Pada uji coba
  pertama, pastikan SBI menerima permintaan saldo sesering itu; jaraknya
  `@interval` di `lib/zahlungs/services/balance_checker.ex`.

### SBI: syarat server

- **IP publik tetap.** SBI menolak permintaan dari IP yang belum didaftarkan
  (RC:92 "Invalid IP"): daftarkan IP server di SBI sebelum uji coba.
- **URL callback** `https://<PHX_HOST>/api/ppob/callback` (tanpa token)
  didaftarkan di SBI. Callback hanya diterima dari IP SBI `183.91.82.154`
  dengan header `rqid` = password akun.
- **Di belakang reverse proxy** (nginx, Caddy), set `TRUSTED_PROXIES` ke
  alamat proxy (mis. `127.0.0.1`), dipisah koma bila lebih dari satu. Tanpa
  itu, semua callback tampak datang dari proxy dan ditolak (401); transaksi
  tetap selesai lewat pengecekan status, hanya lebih lambat.

### SBI: uji coba dengan deposit kecil (SBI tidak punya sandbox)

1. Server di VPS dengan HTTPS dan IP tetap; IP didaftarkan ke SBI;
   `https://<domain>/api/ppob/callback` terdaftar di SBI; `TRUSTED_PROXIES`
   diset bila ada reverse proxy.
2. Untuk usaha yang sudah punya akun deposit: super admin membuka
   `/platform/balances/:id/deposits`, mengubah akunnya ke mode API, penyedia SBI,
   isi Member ID, PIN, Password. Admin usaha itu membukanya di `/admin/deposits` →
   **Tes koneksi** → **Ambil saldo** (tidak memotong saldo). Usaha tanpa akun
   deposit diuji lewat layanan pusat (di atas), dan langkah 9 dan 10 lewat
   `/platform/services/reconcile`.
3. Super admin memilih akun itu untuk tokonya di halaman yang sama. Produknya dari daftar di **Layanan pusat**; admin hanya mengatur untung di Produk layanan:
   pulsa nominal terkecil, token PLN 20.000, tagihan PLN (kode `PLN`).
4. **Cek tagihan** dan **Cek pelanggan** token (tidak memotong saldo).
5. Satu pulsa kecil → cocokkan SN, potongan saldo, dan callback di log server.
6. Satu token PLN 20.000 ke meter sendiri.
7. Satu tagihan PLN milik sendiri.
8. **Cek tagihan** BPJS Kesehatan dengan "Jumlah bulan" 2 → kartu tagihan
   menunjukkan 2 bulan dan total SBI mencakup kedua bulan; bayar hanya bila
   cocok (bila SBI menagih bulan lain, aplikasi menolak dan meminta jumlah
   bulan yang sama).
9. **Pencocokan saldo** di akun deposit dengan saldo SBI → selisih harus nol.
   Bila tidak nol, periksa transaksi yang berstatus gagal: kemungkinan SBI
   memotong saldo untuk kode RC yang kita anggap gagal.
10. **Rekonsiliasi per tanggal** (tautan di halaman akun deposit) untuk hari
    uji itu → semua transaksi uji di golongan Cocok. Ini memastikan empat
    asumsi riwayat SBI: header `rqid` = password tanpa `sign` (bila laporan
    gagal diambil, header salah); tanggal riwayat = tanggal WIB (transaksi
    dekat tengah malam di golongan yang benar); `total_payment` = potongan
    sebenarnya (tidak ada Selisih modal palsu); `ref_1` = kode yang dikirim
    Zahlungs (bila semua "Hanya di …", ref dibaca dari field lain).
    Coba juga satu tanggal tanpa transaksi (harus "Tidak ada transaksi pada
    tanggal ini.", bukan "Riwayat SBI belum bisa diambil") dan tanggal hari
    ini, lalu bandingkan jam yang tampil dengan jam transaksi di aplikasi SBI
    (`created_at` dianggap WIB).

## 9. Koneksi internet di toko

Kasir bekerja lewat server pusat, jadi tiap toko butuh internet selama
berjualan. Yang dilakukan aplikasi sendiri bila koneksi putus:

- Layar menampilkan "Koneksi terputus — menyambung ulang…" dan tombol bayar
  terkunci sampai tersambung lagi.
- Keranjang yang sedang diisi disimpan di browser tablet dan kembali setelah
  tersambung, halaman dimuat ulang, atau tablet dinyalakan ulang, selama shift
  yang sama masih buka. Harga dan stoknya dibaca ulang dari server. Yang
  disimpan hanya nomor barang, jumlah, catatan pesanan dan angka pembayaran,
  tanpa nama barang atau pelanggan.
- Satu keranjang tercatat paling banyak satu kali. Bila pembayaran sudah
  tercatat tapi jawabannya tidak sampai ke tablet, kasir melihat "Penjualan …
  sudah tercatat. Jangan terima pembayaran lagi."

Berjualan **selama** koneksi putus belum bisa. Karena itu siapkan koneksi
cadangan di tiap toko: modem 4G, atau hotspot ponsel yang sudah tersimpan di
daftar WiFi tablet, lebih murah daripada satu jam tidak bisa berjualan. Coba
sekali sebelum dibutuhkan: matikan WiFi utama dan pastikan kasir tersambung
lagi.

## 10. Verifikasi dua langkah (2FA)

Admin dan super admin menyalakannya sendiri dari Profil. Login lalu meminta
password dan kode dari aplikasi autentikator, atau satu kode cadangan.

- **Jam server harus sinkron (NTP).** Selisih lebih dari sekitar 30 detik membuat
  kode ditolak. Periksa dengan `timedatectl` ("System clock synchronized: yes").
- **Pemasangan pertama:** cadangkan database, periksa jam, lalu perbarui. Pastikan
  migrasinya **berhasil sebelum aplikasi di-restart** (bagian 11). Super admin menyalakannya lebih
  dulu dan menyimpan kode cadangan di luar HP yang sama, mencoba perintah
  pemulihan di bawah sekali, lalu menyalakannya lagi. Baru beri tahu pemilik toko.
- **HP dan kode cadangan sama-sama hilang:** telepon dulu nomor yang **sudah
  tercatat** untuk bisnis itu, bukan nomor yang diberikan peminta. Lalu, saat
  aplikasi berjalan (dengan `rpc`, bukan `eval`):

  ```bash
  # Release langsung di server
  _build/prod/rel/zahlungs/bin/zahlungs rpc 'Release.disable_mfa("pemilik@contoh.test")'
  # Docker
  docker exec zahlungs /app/bin/zahlungs rpc 'Release.disable_mfa("pemilik@contoh.test")'
  ```

  2FA akun itu mati, semua sesinya berakhir, dan halamannya yang terbuka ditutup.
  Password tidak berubah. Minta pemiliknya menyalakannya lagi.
- **`SECRET_KEY_BASE` diganti:** kunci 2FA dan kode cadangan yang tersimpan tidak
  berlaku lagi, jadi pemakai 2FA tidak bisa masuk. Pulihkan tiap akun dengan
  perintah di atas; mereka menyalakannya lagi.
- **Kembali ke versi sebelum fitur ini** berarti 2FA tidak diperiksa.

## 11. Catatan saat upgrade

Hal yang berubah bagi pemilik toko setelah versi tertentu dipasang. Beri tahu
mereka sebelum atau saat upgrade.

- **Keranjang tahan putus** (migrasi `20261226200000`): menambah satu kolom dan
  satu indeks unik pada `sales`; penjualan lama tidak berubah. Muat ulang layar
  kasir di tiap tablet sekali setelah upgrade.
- **Rekening tujuan transfer** (migrasi `20261215120000`): Transfer kini harus
  menyebut rekening tujuan. Organisasi yang sudah mencentang Transfer di
  `/admin/payment-methods` **tidak melihat Transfer di kasir, Layanan, maupun
  pelunasan piutang** sampai admin menambahkan minimal satu rekening aktif di
  halaman yang sama (bagian "Rekening tujuan transfer"). Centangnya tetap
  tersimpan; halaman itu menampilkan peringatan "Transfer belum tampil di
  kasir: tambahkan rekening aktif." Transaksi transfer lama tidak berubah
  (tanpa baris "Ke").
- **Layar barista** (migrasi `20261226120000`): cabang kedai kopi kini punya
  nomor antrean. Struknya memuat "Antrean N" untuk penjualan yang berisi menu,
  mulai dari 1 tiap hari, dan di menu ada "Layar barista" (`/barista`). Untuk
  tablet barista, buatkan akun kasir tersendiri di cabang itu dan atur layarnya
  supaya tidak mati sendiri. Toko ritel tidak berubah.
- **Layar panggilan** (migrasi `20261226210000`): jalankan migrasinya **sebelum**
  aplikasi di-restart. Versi baru membaca kolom baru di `stores` pada setiap
  halaman; tanpa kolom itu tidak ada yang bisa login. Tidak ada yang berubah bagi
  toko sampai adminnya membuka Toko > Layar panggilan dan menekan Buat link. Link
  itu dibuka di layar kedai tanpa login: tablet, stik Android TV, atau layar kedua
  komputer (TV pintar lama mungkin tidak sanggup). Ketuk layarnya sekali supaya
  bunyinya menyala, dan atur perangkatnya supaya layar tidak mati sendiri. Muat
  ulang halaman di tablet barista setelah upgrade: halaman yang masih terbuka dari
  versi lama tidak berbunyi untuk pesanan yang masuk selama sambungan putus.
- **Verifikasi dua langkah** (migrasi `20261227100000`): jalankan migrasinya
  **sebelum** aplikasi di-restart. Versi baru membaca kolom baru di `users` dan
  `users_tokens` pada setiap login dan halaman; tanpa kolom itu tidak ada yang
  bisa login. Tidak ada yang berubah sampai admin atau super admin menyalakannya
  sendiri dari Profil (bagian 10).
- **Produk layanan ikut daftar pusat** (migrasi `20261227120000`): produk layanan
  semua usaha mengikuti daftar pengelola di Layanan pusat lewat kode SBI-nya.
  Admin usaha hanya mengatur untung. **Harga jual bisa berubah**, karena modalnya
  kini harga SBI di daftar pusat. Urutannya:
  1. **Masih di versi lama**, pengelola mengisi daftar di Layanan pusat (Salin
     dari usaha), lalu menekan **Perbarui harga**. Kalau versi di server belum
     punya halaman Layanan pusat, upgrade dulu ke versi sebelum migrasi ini.
     Jangan menunda pengisian sampai sesudah upgrade: di versi baru, produk yang
     ditambah atau disalin langsung diikuti semua usaha yang punya kode itu, tanpa
     bisa dilihat dulu. Untuk salinan sesudahnya, tekan Perbarui harga segera.
     Produk yang kodenya tidak ada di daftar tetap dijual dengan harga terakhirnya,
     tetapi untungnya tidak bisa diubah.
  2. Di server: `git pull`, lalu dengan `MIX_ENV=prod` dan variabel lingkungan
     yang biasa: `mix deps.get --only prod` dan `mix compile`.
  3. **Sebelum** `./build.sh` (skrip itu langsung menjalankan migrasi), lihat
     dulu apa yang akan berubah. Perintah ini tidak mengubah apa pun:

     ```bash
     MIX_ENV=prod mix run --no-start -e "Release.preview_service_products()"
     ```

     Dengan Docker, container baru langsung menjalankan migrasi saat dinyalakan.
     Jalankan dulu image barunya hanya untuk perintah ini, dengan variabel
     lingkungan yang sama: `bin/zahlungs eval "Release.preview_service_products()"`.

  4. Kalau daftarnya sudah sesuai: build, migrasi, dan restart **berurutan tanpa
     jeda**, di luar jam ramai. Di antara migrasi dan restart, versi lama tidak
     menampilkan produk yang sudah disambungkan di layar Layanan.

  Beri tahu admin usaha bahwa menu Produk layanan tidak lagi punya Produk baru,
  Ubah, dan Perbarui dari SBI. Rollback migrasi ini mengembalikan produk seperti
  semula: nama, kode, dan modal lamanya masih tersimpan. Kalau perlu kembali ke
  versi lama, jalankan dulu dengan versi baru
  `Release.rollback(Zahlungs.Repo, 20261227120000)`; tanpa itu versi lama tidak
  menampilkan produk yang sudah disambungkan.
- **Promo beli X gratis Y** (migrasi `20261227130000`): jalankan migrasinya
  **sebelum** aplikasi di-restart. Versi baru membaca dua kolom baru di
  `promotions` setiap kali layar kasir dibuka dan nota disimpan; tanpa kolom itu
  tidak ada yang bisa berjualan. Versi lama tetap jalan sesudah migrasi. Tidak
  ada yang berubah sampai admin membuat promo jenis itu. Kalau perlu kembali ke
  versi lama, jalankan dulu dengan versi baru
  `Release.rollback(Zahlungs.Repo, 20261227130000)`: promo beli X gratis Y
  menjadi nonaktif. Tanpa itu layar kasir versi lama gagal dibuka selama ada promo
  jenis itu yang berjalan.

- **Promo minimal belanja** (migrasi `20261228120000`): jalankan migrasinya
  **sebelum** aplikasi di-restart. Versi baru membaca kolom baru di `promotions`,
  `sales` dan `sale_items` setiap kali layar kasir dibuka dan nota disimpan; tanpa
  kolom itu tidak ada yang bisa berjualan. Migrasinya menambah kolom dan
  melebarkan `promotions.kind`; data lama tidak berubah dan versi lama tetap
  jalan. Promo jenis ini baru boleh dibuat **sesudah** server memakai versi baru:
  versi lama tidak memotongnya. Kembali ke versi lama tidak perlu rollback,
  hanya potongannya yang berhenti. Bila kolomnya memang mau dihapus, jalankan
  dengan versi baru `Release.rollback(Zahlungs.Repo, 20261228120000)`: promonya
  menjadi nonaktif, total nota tetap, tetapi rincian potongannya hilang.

- **Untung bawaan** (migrasi `20261228090000`): jalankan migrasinya **sebelum**
  aplikasi di-restart. Versi baru membaca dua kolom baru di layar Layanan dan
  Produk layanan. Tidak ada harga yang berubah sampai super admin mengisi "Untung
  bawaan usaha" di Layanan pusat. Sesudah diisi, semua produk pusat yang belum
  diatur admin langsung dijual di **semua usaha layanan pusat** dengan harga usaha
  ditambah angka itu. Komisi kasir dalam rupiah yang lebih besar dari angka itu
  membuat usahanya rugi, jadi periksa dulu komisinya. Usaha yang sudah mengatur
  semua produknya sendiri tidak ikut, sampai adminnya mencentang produknya di
  Produk layanan dan menekan "Kembalikan ke bawaan". Server yang belum menjalankan
  migrasi `20261227120000` naik dulu ke commit `9685070`: pratinjaunya
  (`Release.preview_service_products()`) di versi ini memerlukan kolom baru.
  Bila kembali ke versi lama, produk bawaan yang belum pernah dijual atau dicek
  berhenti dijual, dan yang sudah pernah memakai untung bawaan saat pertama
  dijual, dicek, atau dihentikan sampai admin mengaturnya.

## 12. Rollback

```bash
bin/zahlungs eval "Release.rollback(Zahlungs.Repo, 20260701170000)"
```

Versi = timestamp file di `priv/repo/migrations/`. Rollback aplikasi = deploy
ulang image/release sebelumnya (DB rollback hanya bila migrasi terbaru memang
harus dibatalkan).
