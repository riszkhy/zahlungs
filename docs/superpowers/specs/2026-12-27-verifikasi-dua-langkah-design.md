# Verifikasi dua langkah (2FA) tahap 1 — desain

Tanggal: 2026-12-27 · Status: disetujui 2026-12-27 · Branch `feat/2fa`

## Latar belakang

Siapa pun yang tahu password admin atau superadmin sekarang langsung masuk.
Admin bisa mengubah harga, pengguna, dan saldo layanan tokonya; superadmin
memegang semua organisasi dan akun SBI. Password bisa tertebak, dipakai ulang di
situs lain, atau dilihat orang di toko. Dengan verifikasi dua langkah, password
saja tidak cukup: perlu juga kode dari HP pemilik akun.

Celah sesi dan batas percobaan login sudah ditutup lebih dulu (tahap 0, merge
`79e1683`); desain ini berdiri di atasnya.

## Tahapan

| Tahap | Isi | Spec |
| ----- | --- | ---- |
| 0 | Sesi yang berakhir menutup halamannya; percobaan dibatasi | selesai |
| **1** | **2FA sukarela, kode cadangan, perintah pemulihan di server** | **ini** |
| 2 | Wajib per peran, reset lewat aplikasi, catatan kejadian keamanan | sendiri |
| 3 | Minta kode lagi sebelum tindakan peka | sendiri |
| 4 | Passkey (bila perlu) | sendiri |

## Keputusan pemilik

Disetujui sesuai usulan pada kolom kedua. Mengubah salah satunya kelak hanya
mengubah bagian yang disebut.

| Pertanyaan | Usulan | Pilihan lain |
| ---------- | ------ | ------------ |
| 1. Siapa yang ditawari? | Admin dan superadmin. Kasir tidak: tabletnya dipakai bergantian, dan tiap ganti orang butuh HP. | Kasir juga boleh |
| 2. "Ingat saya" setelah 2FA aktif? | Tetap ada, 60 hari: kode diminta saat login, bukan tiap hari. Untuk superadmin, dilarang mulai tahap 2 (bersama sesi 12 jam). | Langsung hilang bagi yang memakai 2FA; kode diminta tiap login |
| 3. HP dan kode cadangan sama-sama hilang? | Tahap 1: pengelola menjalankan perintah di server setelah menelepon nomor yang sudah tercatat. Reset lewat aplikasi di tahap 2. | Tombol reset oleh superadmin sudah di tahap 1 |

## Yang dibuat

1. **Menyalakan.** Di halaman profil masing-masing ada bagian "Verifikasi dua
   langkah" dengan status dan tombolnya. Isi password, pindai QR dengan aplikasi
   autentikator (Google Authenticator, Microsoft Authenticator, Aegis, dan
   sejenisnya) atau ketik kuncinya, lalu isi kode 6 angka. Baru aktif setelah
   kodenya benar.
2. **Kode cadangan.** Setelah aktif, 10 kode sekali pakai tampil satu kali untuk
   disalin atau dicetak. Bisa dibuat ulang; yang lama langsung tidak berlaku.
3. **Login dua langkah.** Setelah password benar, halaman kedua meminta kode 6
   angka, atau satu kode cadangan.
4. **Mematikan.** Perlu password dan satu kode (dari aplikasi atau cadangan).
   Ganti HP = matikan lalu nyalakan lagi.
5. **Pemulihan.** Perintah di server mematikan 2FA satu akun.

Akun yang tidak menyalakannya login persis seperti sekarang.

### Di luar cakupan

Kewajiban per peran; reset 2FA orang lain dari aplikasi; catatan kejadian
keamanan; kode ulang sebelum tindakan peka; passkey; kode lewat SMS, WhatsApp,
atau email (di produksi belum ada pengirimnya); "percayai perangkat ini"; PIN
kasir; mengubah tampilan lain di halaman profil.

### Yang tidak boleh terjadi

- Password yang benar, tanpa kode, membuka halaman apa pun dari akun ber-2FA.
- Kunci rahasia atau kode muncul di log, URL, atau tersimpan apa adanya di
  database.
- Pemilik toko terkunci tanpa jalan keluar.
- Kunci yang tidak terbaca dianggap "2FA mati". Bila ragu, tolak.

## Pendekatan

- **A. TOTP ditambah kode cadangan (dipilih).** Berjalan tanpa internet di HP,
  tanpa biaya, tanpa layanan luar. Kekurangannya: kode masih bisa dipancing
  lewat situs tiruan, dan jam server harus tepat.
- B. Passkey: paling tahan situs tiruan, tetapi butuh HTTPS dengan nama domain
  (toko di LAN memakai alamat IP) dan pemulihan yang lebih rumit. Bisa
  ditambahkan kelak di samping A.
- C. Kode lewat email/SMS/WhatsApp: butuh pengirim yang belum ada, berbiaya, dan
  nomor bisa diambil alih.

Untuk **mencegah login setengah jadi dipakai**, ada dua cara: memeriksa 2FA di
tiap plug dan `on_mount`, atau di satu tempat. Dipilih satu tempat, yaitu
`Accounts.get_user_by_session_token/1`, yang dilalui semua plug, LiveView, dan
cookie "Ingat saya". Halaman baru kelak ikut terlindungi tanpa kode tambahan.

## Alur dan tampilan

### Login

```
/users/log_in                      /users/log_in/code
┌────────────────────────┐         ┌──────────────────────────────┐
│ Email    [__________]  │         │ Verifikasi dua langkah       │
│ Password [__________]  │  ──▶    │ Buka aplikasi autentikator.  │
│ [ ] Ingat saya         │         │ Kode 6 angka [ _ _ _ _ _ _ ] │
│ [ Masuk ]              │         │ [ Lanjut ]                   │
└────────────────────────┘         │ Pakai kode cadangan          │
                                   │ Masuk dengan akun lain       │
                                   └──────────────────────────────┘
```

- "Pakai kode cadangan" membuka halaman yang sama dengan isian kode cadangan
  (`?cara=cadangan`). Isian kode fokus sendiri, `inputmode="numeric"`,
  `autocomplete="one-time-code"`. Spasi diabaikan.
- Halaman kedua berlaku 5 menit; setelah itu kembali ke login: "Waktu habis.
  Silakan masuk lagi."
- "Masuk dengan akun lain" membuang login yang belum selesai.
- Halaman yang semula dituju (`user_return_to`), pilihan "Ingat saya", dan posisi
  untuk catatan login ikut terbawa. Cookie dan catatan login baru ditulis setelah
  kode benar.
- Status akun diperiksa lagi saat kode dikirim: akun nonaktif atau organisasi
  yang ditangguhkan di antaranya ditolak dengan pesan yang sudah ada.
- Setelah masuk dengan kode cadangan: "Kode cadangan terpakai, sisa N."

| Keadaan | Pesan |
| ------- | ----- |
| Kode salah | Kode salah. Pastikan jam HP Anda otomatis. |
| Kode sama dipakai lagi | Kode ini sudah dipakai. Tunggu kode berikutnya. |
| Kode cadangan salah atau sudah dipakai | Kode cadangan salah atau sudah dipakai. |
| Terlalu sering | Terlalu banyak percobaan kode. Coba lagi dalam N menit. |
| Kunci tidak terbaca | Verifikasi tidak bisa diperiksa. Hubungi pengelola Zahlungs. |

### Menyalakan, mematikan, membuat ulang kode

Alamatnya `/users/two_factor` (admin) dan `/platform/two_factor` (superadmin):
dua rute ke controller yang sama, masing-masing di scope yang sudah ada, sehingga
aturan siapa boleh masuk tidak dilonggarkan.

| Rute (di bawah alamat itu) | Guna |
| -------------------------- | ---- |
| `GET /` | status; sisa kode cadangan; formulir sesuai status |
| `POST /setup` | periksa password, buat kunci baru, lalu ke `GET /setup` |
| `GET /setup` | QR, kunci untuk diketik, isian kode |
| `POST /enable` | periksa kode, aktifkan, tampilkan kode cadangan |
| `POST /recovery_codes` | password dan kode; ganti semua kode cadangan |
| `DELETE /` | password dan kode; matikan |

- Kunci yang belum dikonfirmasi berlaku 10 menit; memulai lagi menggantinya.
- Kode cadangan ditampilkan langsung sebagai jawaban `POST`, tidak pernah lewat
  `GET`, dengan tombol "Salin semua" dan "Cetak". Halaman itu dan halaman QR
  dikirim `cache-control: no-store`.
- Sisa kode 3 atau kurang: peringatan di bagian "Verifikasi dua langkah".
- Saat diaktifkan, **semua sesi lain akun itu diakhiri** dan halamannya ditutup;
  sesi yang dipakai tetap.
- Kasir tidak melihat bagian ini dan tidak bisa menyalakannya (peran dibaca dari
  database). Admin ber-2FA yang diubah menjadi kasir tetap ber-2FA: ia masih
  melihat bagian ini, bisa mematikan dan membuat ulang kode, tetapi tidak bisa
  menyalakannya lagi.

## Data

Satu migrasi:

- `users.mfa_enabled_at` (nil = mati). **Satu-satunya penanda aktif.**
- `users_tokens.mfa_at`: kapan sesi ini lolos kode; nil = hanya password.
- `user_totps`: `user_id` (unik, ikut terhapus), `secret` (terenkripsi),
  `last_used_step`, waktu. Baris tanpa `users.mfa_enabled_at` = pemasangan yang
  belum selesai.
- `user_recovery_codes`: `user_id` (ikut terhapus), `code_hash`, `used_at`,
  waktu; unik per (`user_id`, `code_hash`).

Dua tabel baru tidak punya `organization_id`: milik satu pengguna dan dibaca
sebelum organisasinya diketahui. Kueri ke `users` pada langkah login memakai
`skip_org_id: true`.

## Aturan

1. **Pintu tunggal.** `get_user_by_session_token/1` menolak sesi dengan `mfa_at`
   nil bila penggunanya punya `mfa_enabled_at`. Login yang berjalan bersamaan
   dengan pengaktifan juga tertolak di sini.
2. **Login setengah jadi bukan sesi.** Setelah password benar, dibuat token
   konteks `"mfa_pending"` (disimpan sebagai hash, 5 menit) di kunci sesi
   sendiri, tidak pernah di `:user_token`. Sesi peramban diperbarui lebih dulu,
   seperti login biasa. Token dihapus dalam transaksi yang membuat sesi, jadi
   sekali pakai. Ganti atau reset password dan penonaktifan akun ikut
   menghapusnya (semuanya sudah menghapus token segala konteks).
3. **Kode TOTP:** SHA-1, 6 angka, 30 detik (yang didukung semua aplikasi);
   diterima langkah sekarang dan satu langkah sebelum atau sesudahnya, dibanding
   dengan `secure_compare`.
4. **Satu kode sekali pakai.** `last_used_step` dinaikkan dengan satu `UPDATE`
   yang mensyaratkan nilai lama lebih kecil; bila tidak ada baris berubah, kode
   ditolak. Berlaku juga untuk kode yang dipakai saat menyalakan.
5. **Kode cadangan:** 10 huruf/angka acak tanpa karakter yang mirip, ditulis
   `XXXXX-XXXXX`; huruf kecil dan tanpa tanda hubung diterima. Disimpan sebagai
   HMAC-SHA256 dengan kunci turunan `secret_key_base`. Pemakaian = satu `UPDATE`
   dengan syarat `used_at` kosong.
6. **Kunci rahasia** 160 bit, dienkripsi dengan cara yang sama seperti kredensial
   akun deposit tetapi dengan garam (salt) sendiri. Kunci tak terbaca: login
   ditolak dan dicatat di log, tidak pernah dilewati.
7. **Batas tebakan:** 5 kode salah per pengguna per 15 menit, dari alamat mana
   pun, dihitung sebelum diperiksa (`LoginThrottle.attempt/2`), untuk TOTP dan
   kode cadangan bersama-sama, saat login maupun di halaman pengaturan. Kode yang
   benar menghapus hitungan. Kode yang benar saat batas tercapai tetap ditolak.
   Penolakan karena batas dicatat di log aplikasi (id pengguna, tanpa kode).
8. **Password di halaman pengaturan** diperiksa lewat
   `UserAuth.checking_password/2` yang sudah ada.
9. **Ganti password sendiri** membuat sesi baru. Sesi itu membawa tanda "lolos
   kode" bila sesi lama memilikinya; kalau tidak, pengguna akan terlempar keluar.
   Password yang direset orang lain **tidak** mematikan 2FA.
10. **Menyalakan dan mematikan** mengunci baris `users` (`FOR UPDATE`) dan
    memeriksa status di database, bukan struct yang dibawa halaman.

## Letak kode

- `Zahlungs.Accounts.Mfa`: `start_setup/1`, `pending_setup/1`, `enable/4`,
  `verify/2` (TOTP atau cadangan), `replace_recovery_codes/1`, `disable/1`,
  `recovery_codes_left/1`. Skema `UserTotp` dan `UserRecoveryCode`. Waktu
  menjadi argumen opsional supaya bisa dites.
- `Zahlungs.Encryption`: enkripsi yang sekarang ada di `Deposits.Credentials`
  dipindah ke sini dengan garam sebagai argumen. `Credentials` tetap memakai
  garam lamanya, sehingga kredensial yang tersimpan tetap terbaca.
- `UserAuth`: `begin_code_step/3`; `log_in_user/3` membuat sesi tanpa tanda
  2FA (tertolak pada akun ber-2FA, jadi salah panggil berakibat aman);
  `log_in_verified/4` dipakai setelah kode benar; `renew_login/2` untuk dua
  controller ganti password.
- `UserSessionCodeController` (langkah kedua login) dan `TwoFactorController`.
  Controller biasa, bukan LiveView: keduanya harus menulis sesi.
- Pustaka baru `nimble_totp ~> 1.0` (kecil, tanpa layanan luar). QR memakai
  `eqrcode` yang sudah ada, digambar di server; kunci tidak pernah dikirim ke
  pembuat QR luar.
- `:filter_parameters` ditambah `"totp"` dan `"recovery"`; nama isian memakai
  kata itu.

## Pemulihan dan operasional

- Perintah, dijalankan saat aplikasi hidup (contoh dengan email karangan):

  ```
  bin/zahlungs rpc 'Release.disable_mfa("pemilik@contoh.test")'
  ```

  Mematikan 2FA, menghapus kunci dan kode cadangan, mengakhiri semua sesi akun
  itu, dan menutup halamannya. Password tidak berubah. Email tak dikenal atau 2FA
  yang memang mati: pesan jelas, tidak mengubah apa pun.
- **Prosedur sebelum menjalankannya:** telepon nomor yang sudah tercatat untuk
  bisnis itu, bukan nomor yang diberikan peminta.
- Jam server harus sinkron (NTP); selisih lebih dari sekitar 30 detik membuat
  kode ditolak.
- **Mengganti `SECRET_KEY_BASE`** membuat semua kunci dan kode cadangan tidak
  berlaku: akun ber-2FA perlu dipulihkan dengan perintah di atas. Ini menambah
  peringatan yang sudah ada di `docs/DEPLOYMENT.md`.
- Kembali ke versi aplikasi sebelum fitur ini berarti 2FA tidak diperiksa.
- `CLAUDE.md` dan `docs/DEPLOYMENT.md` diperbarui bersama kodenya.

## Risiko yang diterima

- Orang yang **sudah tahu password** punya 480 tebakan sehari, peluang berhasil
  sekitar 0,14% per hari. Percobaan yang ditolak karena batas dicatat di log;
  pemberitahuan ke pemilik ada di tahap 2.
- Orang yang sama bisa membuat pemilik tertahan 15 menit berulang kali. Jalan
  keluarnya: ganti password dari sesi yang masih terbuka, atau minta admin lain
  meresetnya. Admin tunggal tanpa sesi terbuka harus masuk di sela-sela batas itu.
- Hitungan percobaan ada di memori dan kembali nol saat server dimulai ulang,
  sama seperti batas login sekarang.
- Perangkat yang "diingat" tidak dimintai kode selama 60 hari (keputusan 2).
- Situs tiruan masih bisa memancing password dan kode sekaligus.

## Pengujian

Tes ditulis lebih dulu, menurut aturan di atas:

- **Pintu:** sesi hanya-password pada akun ber-2FA ditolak di halaman biasa,
  halaman admin, halaman platform, `on_mount`, dan lewat cookie "Ingat saya";
  begitu pula token `mfa_pending` yang ditaruh sebagai `:user_token`.
- **Login:** tidak ada cookie atau catatan login sebelum kode benar; tujuan
  semula dan "Ingat saya" terbawa; token lewat 5 menit, dipakai dua kali, atau
  terhapus karena ganti password ditolak; akun dinonaktifkan atau organisasi
  ditangguhkan di antara dua langkah ditolak.
- **Kode:** contoh resmi RFC 6238; langkah −1, 0, +1 diterima dan ±2 ditolak;
  kode yang sama dan kode cadangan yang sama tidak bisa dua kali; batas 5 kali
  berlaku lintas alamat dan lintas TOTP/cadangan.
- **Pengaturan:** belum aktif sebelum kode benar; sesi lain diakhiri; pemasangan
  lewat 10 menit ditolak; password salah ditolak; kasir ditolak; ganti password
  (admin dan superadmin) tidak mengeluarkan pengguna ber-2FA.
- **Penyimpanan:** kunci dan kode cadangan tidak ada apa adanya di database;
  kunci tak terbaca menolak login; kredensial deposit lama tetap terbaca setelah
  enkripsi dipindah.
- **Perintah pemulihan**, dan semua tes login yang ada tetap lulus.

Dicoba dengan tangan sebelum dipakai: memindai QR dengan HP sungguhan, dan satu
putaran nyalakan, keluar, masuk, kode cadangan, matikan di peramban.

## Urutan pemasangan di server

1. Cadangkan database, periksa `timedatectl` (jam sinkron), lalu perbarui seperti
   biasa (satu migrasi, hanya menambah kolom dan tabel).
2. Superadmin menyalakan 2FA lebih dulu dan menyimpan kode cadangannya di luar
   HP yang sama.
3. Coba perintah pemulihan sekali pada akun itu, lalu nyalakan lagi.
4. Baru beri tahu para pemilik toko.
