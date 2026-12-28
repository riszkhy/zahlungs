# Information Architecture (IA) — Zahlungs POS

Dokumen ini memetakan struktur informasi aplikasi: peran pengguna, peta situs,
navigasi, hierarki halaman, dan alur utama. Sumber kebenaran: `router.ex`,
`layouts.ex`, dan modul LiveView per halaman.

## 1. Peran (Roles)

| Peran       | Deskripsi                                                        |
| ----------- | ---------------------------------------------------------------- |
| **Guest**   | Belum login. Login / reset password (akun dibuat admin), daftar bisnis (`/signup`), dan halaman pelanggan kedai: pesan dari meja (`/m/:token`), layar panggilan (`/q/:token`). |
| **Cashier** | Operasional harian: transaksi, shift, riwayat.                    |
| **Admin**   | Semua akses Cashier + master data, user, supplier, dan laporan.   |

Aturan akses berlapis (router):

- `redirect_if_user_is_authenticated` — halaman auth hanya untuk guest.
- `require_authenticated_user` + `:ensure_authenticated` — halaman operasional.
- `require_admin_user` + `:ensure_admin` — halaman back-office/admin.

## 2. Peta Situs (Sitemap)

```
/                               → redirect ke /home (landing)
│
├── Pelanggan kedai kopi (tanpa login, lewat link atau QR)
│   ├── /m/:token               Pesan dari meja
│   └── /q/:token               Layar panggilan: nomor antrean yang siap dan yang dibuat
│
├── Auth (guest only)
│   ├── /users/log_in           Login
│   ├── /users/log_in/code      Kode verifikasi dua langkah (setelah password)
│   ├── /users/reset_password   Minta reset password (email)
│   └── /users/reset_password/:token
│
├── Operasional (login: cashier + admin)
│   ├── /home                   Dashboard ringkas (penjualan hari ini, stok rendah)
│   ├── /cashier                Layar kasir (POS)
│   │     ├─ Gate: buka shift (modal awal) sebelum transaksi
│   │     ├─ Banner shift: Catat kas · Close shift
│   │     ├─ Cari produk / scan barcode (keyboard & kamera HP)
│   │     ├─ Keranjang → metode bayar (Tunai / Piutang; lainnya disabled) → Complete Sale → popup konfirmasi
│   │     ├─ Piutang: cari pelanggan → sisa utang & nota → terima pelunasan
│   │     └─ Modal struk: Print receipt · Koreksi/batalkan · New Transaction
│   ├── /barista                Layar barista (kedai kopi): pesanan yang sudah dibayar, satu kartu per pesanan
│   ├── /services               Layanan PPOB: catat pulsa/paket/token/tagihan (PLN, BPJS, PDAM…),
│   │     │                     lalu tandai berhasil (token/SN) atau gagal
│   │     ├── /services/history       Riwayat layanan: semua transaksi cabang (filter tanggal, status,
│   │     │                           kategori, cari nomor/kode, paginasi); admin: Koreksi status
│   │     └── /services/:id/receipt   Struk layanan versi cetak
│   ├── /commissions            Komisi saya (kasir): komisi layanan sukses yang dicatat sendiri
│   ├── /catalog                Katalog produk (browse, cari, filter, paginasi)
│   ├── /sales                  Riwayat transaksi (filter tanggal, paginasi)
│   │     └── /sales/:id        Detail + struk · Batalkan (koreksi) · Return (admin)
│   │           └── /sales/:id/receipt   Struk versi cetak
│   ├── /customer_payments/:id/receipt   Struk pelunasan piutang versi cetak
│   ├── /shifts                 Riwayat shift (cashier: milik sendiri; admin: semua)
│   │     ├── /shifts/:id       Detail: rekonsiliasi, transaksi, gerakan kas
│   │     └── /shifts/:id/print Laporan X (shift buka) / Z (shift tutup), kertas thermal 58 mm
│   ├── /users/settings         Profil: ubah nama, email, password
│   └── /users/two_factor       Verifikasi dua langkah (admin)
│
└── Back-office (admin only)
    ├── /products               Manajemen produk (+ /new, /:id/edit — modal form)
    ├── /products/options       Pilihan menu: ukuran, gula, tambahan (kedai; + /new, /:id/edit)
    ├── /categories             Manajemen kategori (+ /new, /:id/edit)
    ├── /admin/users            Manajemen user (list, buat, ubah role,
    │                           reset password)
    ├── /admin/stores           Manajemen toko/cabang (ubah, aktif/nonaktif)
    ├── /admin/stores/register  Daftar cabang: wizard 2 langkah (data toko, kasir pertama opsional)
    ├── /admin/stores/:id/tables Meja kedai kopi: jumlah meja, QR per meja, Ganti QR, Cetak (/print)
    ├── /admin/stores/:id/screen Layar panggilan kedai kopi: buat link, QR, Ganti link
    ├── /admin/logins           Riwayat login + lokasi (filter toko & user)
    ├── /admin/suppliers        Manajemen supplier/consignor (+ /new, /:id/edit)
    ├── /admin/customers        Pelanggan piutang: utang, limit (+ /new, /:id/edit)
    ├── /admin/payment-methods  Metode pembayaran yang dipakai organisasi (Tunai selalu aktif) dan rekening tujuan transfer
    ├── /admin/promotions       Promo: %, Rp per barang, beli X gratis Y, minimal belanja, tanggal, cabang
    │                           (+ /new, /:id/edit); batas diskon manual kasir (%)
    │     └── /admin/customers/:id   Kartu piutang: batalkan pelunasan, kembalikan kelebihan
    ├── /admin/services         Produk layanan PPOB dari daftar pusat: atur untung, berhenti jual
    │     ├── /admin/services/export.xlsx   Export Excel, mengikuti filter kategori
    │     └── /admin/services/commission    Komisi kasir per kategori: persen dari margin atau rupiah per transaksi
    ├── /admin/deposits         Akun deposit sendiri (usaha yang masih punya): perkiraan saldo, isi ulang,
    │                           pencocokan (+ /:id); akunnya diatur pengelola
    │     └── /admin/deposits/:id/reconcile   Rekonsiliasi per tanggal dengan riwayat SBI (akun api)
    ├── /admin/service-balance  Saldo layanan di pengelola: mutasi, ajukan isi saldo; tautan ke /admin/deposits bila punya akun
    ├── /reports/sales          Laporan penjualan (ringkasan, harian, per kasir,
    │                           per kategori, produk terlaris)
    ├── /reports/stock          Laporan stok (nilai persediaan, stok rendah/habis)
    ├── /reports/consignment    Settlement konsinyasi (payable/dibayar di rentang, sisa utang s.d. tanggal akhir
    │                           + sisa stok titipan per produk)
    ├── /reports/services       Laporan layanan (berhasil/gagal, nilai, modal, margin per kategori,
    │                           komisi kasir, margin bersih)
    ├── /reports/commissions    Komisi kasir per kasir + rincian transaksinya
    ├── /reports/receivables    Laporan piutang (utang per pelanggan, lewat jatuh tempo,
    │                           pelunasan per cara bayar dan per toko)
    ├── /reports/daily-z        Rekap harian satu toko (semua shift yang dibuka pada
    │   │                       tanggal itu; toko dari navbar)
    │   └── /reports/daily-z/print  Cetak rekap harian, kertas thermal 58 mm
    └── /dashboard              Phoenix LiveDashboard (dev/test saja)
```

## 3. Navigasi Global (header hijau, responsive + hamburger)

Urutan link disesuaikan peran:

| Link        | Guest | Cashier | Admin | Tujuan                 |
| ----------- | :---: | :-----: | :---: | ---------------------- |
| Beranda     |   –   |    ✓    |   ✓   | `/home`                |
| Kasir       |   –   |    ✓    |   ✓   | `/cashier`             |
| Layanan     |   –   |    ✓    |   ✓   | `/services`            |
| Layar barista (kedai) | – | ✓  |   ✓   | `/barista`             |
| Riwayat layanan | – |    ✓    |   ✓   | `/services/history`    |
| Katalog     |   –   |    ✓    |   ✓   | `/catalog`             |
| Penjualan   |   –   |    ✓    |   ✓   | `/sales`               |
| Shift       |   –   |    ✓    |   ✓   | `/shifts`              |
| Produk      |   –   |    –    |   ✓   | `/products`            |
| Kategori    |   –   |    –    |   ✓   | `/categories`          |
| Pengguna    |   –   |    –    |   ✓   | `/admin/users`         |
| Toko        |   –   |    –    |   ✓   | `/admin/stores`        |
| Pemasok     |   –   |    –    |   ✓   | `/admin/suppliers`     |
| Produk layanan | – |    –    |   ✓   | `/admin/services`      |
| Saldo layanan |   –   |    –    |   ✓   | `/admin/service-balance` |
| Laporan penjualan |   –   |    –    |   ✓   | `/reports/sales`       |
| Laporan stok |   –   |    –    |   ✓   | `/reports/stock`       |
| Laporan titipan |   –   |    –    |   ✓   | `/reports/consignment` |
| Laporan layanan | – |   –    |   ✓   | `/reports/services`    |
| Komisi kasir | –   |    –    |   ✓   | `/reports/commissions` |
| Komisi saya |   –   |    ✓    |   –   | `/commissions`         |
| Profil      |   –   |    ✓    |   ✓   | `/users/settings` (superadmin: `/platform/profile`) |
| Verifikasi dua langkah | – | – |   ✓   | `/users/two_factor` (superadmin: `/platform/two_factor`), dari Profil |
| Masuk       |   ✓   |    –    |   –   | `/users/log_in`        |
| Keluar      |   –   |    ✓    |   ✓   | DELETE `/users/log_out`|

## 4. Hierarki Konten per Halaman

### /home — Beranda (beda per peran)
**Admin:**
1. Kartu shift sendiri
2. **Penjualan hari ini** — total dan jumlah transaksi; saat "Semua toko" ditambah
   tabel per toko (semua toko aktif, Rp 0 juga, hari ini menurut jam toko itu)
3. **Perlu tindakan** — hanya yang ada isinya, tiap baris tautan: pesanan meja
   menunggu (kedai; `/cashier?pesanan=1`, "· terlama N mnt" bila > 10 menit,
   angkanya ikut berubah saat ada pesanan), shift terbuka
   > 24 jam (`/shifts`), layanan menunggu dikembalikan (`/services`), layanan
   perlu keputusan admin (`/admin/deposits`), pelanggan dengan piutang lewat
   jatuh tempo (`/reports/receivables?overdue=true`), produk stok menipis
   (`/reports/stock`); kosong → "Tidak ada yang perlu diurus."
   - **Siapkan pesan meja** (kedai aktif tanpa meja, per kedai) — "Atur meja &
     QR" ke `/admin/stores/:id/tables`, atau "Tidak pakai pesan meja" yang
     menyembunyikannya untuk kedai itu selamanya
4. **Shift yang masih buka** — kasir, sejak kapan, lama; > 24 jam ditandai
   - **Terlaris hari ini** (kedai saja; "Semua toko" bila organisasinya kedai)
     — 5 teratas menurut jumlah terjual, nilai penjualan, tautan laporan
     penjualan; kosong → "Belum ada penjualan hari ini."
5. Kartu kecil Produk aktif dan Kategori, daftar 5 stok terendah, pintasan

**Kasir:** kartu shift, pintasan besar sesuai tokonya — Kasir; Pesanan meja (N)
di kedai (`/cashier?pesanan=1` membuka panelnya, N ikut berubah) dan Layar
barista (`/barista`); Layanan,
Riwayat layanan, Komisi saya bila toko punya akun deposit aktif, selain itu
Penjualan — dan satu baris "Penjualan toko hari ini". Tanpa angka katalog atau
organisasi.

### /cashier — POS (inti aplikasi)
1. **Shift gate** — tanpa shift terbuka: form modal awal (format ribuan)
2. **Banner shift** — info shift + aksi *Catat kas* & *Close shift*
3. **Gerakan kas shift ini** — daftar in/out (setoran, pengeluaran, bayar konsinyasi)
4. **Pencarian produk** — teks / scan barcode (keyboard wedge & kamera HP);
   beep sukses/gagal
5. **Keranjang** — qty ± , hapus baris, subtotal per baris. Barang yang kena
   promo: harga normal dicoret, nama promo dan potongannya; ringkasan
   menampilkan **Hemat promo**. Satu promo per barang (potongan terbesar);
   barang titipan tidak kena promo. Promo "beli 2 gratis 1" memotong sendiri
   barang yang gratis; bila tinggal kurang barang gratisnya, di bawah daftar
   muncul "Beli 2 gratis 1: tambah 1 Es Teh lagi, gratis" (barang termurah yang
   masih ada stoknya; yang lebih mahal menaikkan total). Promo minimal belanja
   satu baris sendiri di bawah Subtotal, dengan nama promonya; mulai setengah
   dari batasnya muncul "Belanja Rp 100.000 potong Rp 10.000: kurang Rp 8.000
   lagi". Diskon manual kasir dibatasi admin (pesan "Diskon maksimal N% dari
   subtotal.", atau "dari subtotal setelah promo." bila ada promo belanja).
6. **Pembayaran** — discount/tax, metode (hanya yang diaktifkan admin di
   **/admin/payment-methods**; tidak tampil bila hanya Tunai), amount paid
   (format ribuan), kembalian.
   **Piutang**: cari atau tambah pelanggan (pelanggan baru limit 0, limit
   diatur admin), tampil utang, limit dan sisa limit; isi uang muka tunai
   (boleh 0, harus kurang dari total) dan jatuh tempo (bawaan +30 hari).
   Selesai hanya bila utang nota ini muat di sisa limit.
7. **Modal struk** — ringkasan, print, koreksi/batalkan, transaksi baru
8. **Modal tutup shift** — opening + cash sales + cash in − cash out =
   expected; hitung fisik → variance (preview berwarna); peringatan bila ada
   keranjang tertunda (shift tetap bisa ditutup)
9. **Tunda** — keranjang disimpan dengan catatan opsional lalu dikosongkan.
   **Ditunda (N)** di atas pencarian: catatan atau "3 item · Rp 45.000 ·
   14:05", umur, **Lanjutkan** / **Hapus**. Bisa dilanjutkan kasir mana pun di
   toko itu, sekali saja; harga dan stok dibaca ulang (barang habis/terhapus
   dibuang, jumlah dipotong ke stok). Lanjutkan saat keranjang berisi:
   keranjang di layar ikut ditunda. Tidak mengubah stok, kas, maupun laporan.
10. **Piutang (pelunasan)** — tombol di atas pencarian: cari pelanggan → sisa
    utang dan nota belum lunas (jatuh tempo, lewat jatuh tempo merah) →
    jumlah (bawaan: sisa utang, boleh sebagian), cara bayar (metode
    yang aktif, tanpa Piutang), catatan → **Terima pelunasan** → tautan struk pelunasan.
    Pelunasan melunasi nota terlama dulu; tunai masuk laci shift ini, toko
    mana pun asal utangnya.

### Promo
- Admin membuat promo di **/admin/promotions**: nama, jenis (%, Rp per barang,
  beli X gratis Y, atau minimal belanja), nilai atau jumlah beli dan gratis, tanggal
  mulai–selesai (tanggal lokal cabang, keduanya termasuk), semua cabang atau
  cabang pilihan, produk (cari) dan/atau kategori. Status: Berjalan / Terjadwal
  / Selesai / Nonaktif.
- **Beli X gratis Y**: semua barang yang dipilih promo itu dihitung bersama.
  Dari yang termahal, setiap X+Y barang ada Y yang gratis, yaitu yang termurah
  di kelipatan itu; sisa yang tidak genap dibayar. Barang yang punya potongan %
  atau Rp sendiri hanya ikut bila totalnya jadi lebih hemat.
- **Minimal belanja, potong Rp atau %**: tanpa produk atau kategori. Dihitung
  dari semua barang di nota setelah promo produk, tanpa barang titipan. Satu
  potongan per nota (yang terbesar), tidak berlaku kelipatan; yang % bisa diberi
  maksimal potongan. Bisa bersama promo produk. Untuk bertingkat, buat beberapa
  promo.
- Struk menampilkan promo per barang dan total hemat; promo minimal belanja satu
  baris di bawah Subtotal, harga tiap barang tetap. Laporan penjualan:
  kartu **Potongan promo** dan tabel **Per promo**.

### Piutang (kasbon)
- Nota piutang dihitung sebagai omzet di hari dijual; laci shift hanya
  menerima uang mukanya. Tutup shift dan detail shift menampilkan "Penjualan
  piutang" dan "Pelunasan piutang" (tunai / non-tunai).
- Retur nota piutang (admin) mengembalikan uang muka saja; void mengikuti
  aturan biasa. Pelunasan yang sudah masuk tetap: saldo bisa jadi **lebih
  bayar**, yang mengurangi nota berikutnya atau dikembalikan admin
  (*Kembalikan kelebihan*, kas keluar dari laci admin).
- Pelunasan salah input dibatalkan admin (dengan alasan) selama shift
  penerimanya masih terbuka.

### /sales — Riwayat
- Tabel: code, tanggal, kasir, item, total, status (completed/returned/void)
- Detail: struk + status + alasan void; aksi *Batalkan (koreksi)* (pemilik/
  admin), *Return/Refund* (admin)

### /shifts — Riwayat shift
- Tabel: #, kasir (nama + email), buka/tutup, status, variance
- Detail: rekonsiliasi penuh (cash/non-cash, cash in/out, counted, variance),
  transaksi shift, gerakan kas

### /reports/consignment — Settlement titipan
1. Filter tanggal
2. Kartu: omzet titipan · harus dibayar & dibayar (rentang ini) · sisa utang s.d. tanggal akhir (kumulatif)
3. Tabel per supplier
4. Sisa stok titipan per produk (bisa dikembalikan)

### /admin/users
- Tabel: name, email, role, status, joined
- Aksi: make admin/cashier (bukan diri sendiri), reset password (bukan diri
  sendiri), buat user baru (modal)

### /products, /categories, /admin/suppliers
- Pola sama: tabel + modal create/edit + soft delete
- Form produk: SKU auto (3 konsonan kategori + counter), barcode (unik,
  boleh kosong, scan kamera), harga beli↔margin↔harga jual (dua arah,
  format ribuan), blok konsinyasi (checkbox + supplier, label harga titip)
- Produk berjenis Menu: centang grup pilihan yang ditanyakan kasir ("Pilihan")

### /products/options (Pilihan menu, kedai kopi)
- Dibuka dari Produk bila organisasi atau salah satu cabangnya kedai kopi
- Grup "Pilih satu" (Ukuran, Gula) atau "Boleh beberapa" (Tambahan); tiap
  pilihan punya harga dan modal tambahan, Bawaan (hanya yang tanpa harga
  tambahan) dan Habis; urutan grup sama dengan yang dilihat kasir
- "Dipakai di": menu per kategori, dengan Pilih semua. Hapus grup bertanya
  dulu dan menyebut jumlah menunya
- Di /cashier (kedai): mengetuk menu yang punya pilihan membuka popup (pilihan,
  Catatan, harga jadi); Ubah di baris keranjang membukanya lagi, untuk semua
  atau "1 saja". Pilihan yang habis atau dihapus disebut saat Bayar dan
  barisnya diminta dilengkapi. Struk mencetak pilihan dan catatannya

## 5. Alur Utama (Task Flows)

```
Transaksi normal:
  login → /cashier → buka shift → scan/cari → keranjang → Tunai + amount
  → Complete Sale → popup konfirmasi → struk (print) → New Transaction

Koreksi salah input:
  struk → "Koreksi / batalkan" → /sales/:id → Batalkan (koreksi) + alasan
  → stok balik, status void → input ulang di /cashier
  (shift sudah tutup → hanya admin)

Bayar supplier titipan dari laci:
  /cashier (shift terbuka) → Catat kas → tipe "Bayar konsinyasi" + supplier
  + jumlah → expected cash turun → tercatat "sudah dibayar" di
  /reports/consignment

Tutup kas harian (±4 shift/hari):
  Close shift → hitung fisik → variance → catatan → shift tersimpan
  → riwayat & audit di /shifts/:id

Kelola user (admin):
  /admin/users → New User / ubah role / Reset password (sesi lama user
  otomatis diakhiri)
```

## 6. Status & Terminologi

| Istilah          | Arti                                                      |
| ---------------- | --------------------------------------------------------- |
| `completed`      | Transaksi sah; masuk omzet, laporan, expected cash         |
| `returned`       | Barang dikembalikan pelanggan; stok balik, keluar omzet    |
| `void`           | Koreksi kesalahan input kasir; stok balik, keluar omzet    |
| Shift `open`     | Sesi kas berjalan; wajib ada sebelum transaksi             |
| Shift `closed`   | Sudah rekonsiliasi (expected vs counted → variance)        |
| Konsinyasi       | Titip jual; bayar supplier hanya untuk yang laku (Model A) |
| Harga titip      | `purchase_price` produk konsinyasi (dibayar ke supplier)   |
| Cash movement    | Uang laci masuk/keluar di tengah shift                     |

## 7. Dokumen Terkait

- `docs/PRD-POS.md` — kebutuhan produk
- `docs/SPRINT-PLAN.md` — rencana sprint awal
- `docs/CONCEPT-cashier-shift.md` — konsep shift kasir
- `docs/SPRINT-konsinyasi.md` — sprint konsinyasi (Model A)
- `docs/SPRINT-cash-movements.md` — sprint kas laci + bayar konsinyasi
- `docs/SPRINT-void-koreksi.md` — sprint void/koreksi invoice

## Multi-toko

- **Toko aktif.** Kasir terikat ke tokonya (nama toko tampil di navbar). Admin
  memilih toko lewat pemilih di navbar, termasuk **"Semua toko"**; pilihan
  disimpan di session.
- **Per toko:** stok, shift, gerakan kas, penjualan, struk. Katalog, kategori,
  supplier, dan user dikelola terpusat.
- **Kasir hanya melihat tokonya sendiri**: `/sales`, `/sales/:id`, struk,
  `/shifts/:id`, dan stok di `/catalog` serta `/cashier`. Data toko lain = 404.
- **"Semua toko" (admin):** laporan dan daftar digabung, laporan penjualan
  menambah rincian per toko, stok tampil sebagai jumlah semua toko. Tidak bisa
  membuka shift atau mengubah stok — pilih satu toko dulu.
- **Layar kasir** selalu memakai toko dari shift yang sedang terbuka, walaupun
  admin sudah memindahkan pemilih toko.
- **Login:** lokasi (lat/long) dari browser dicatat bila diizinkan; tidak
  pernah menolak login. Lima kali salah password untuk email yang sama menahan
  login 15 menit.

## Tampilan tablet (kasir)

- **Bar atas:** Kasir, Layanan, Penjualan, Shift, Katalog selalu satu ketukan; toko aktif;
  tombol **Menu** membuka laci berisi semua link, dikelompokkan *Kasir* / *Admin*
  / *Akun* (Profil, Keluar).
- **/cashier, mendatar** (lebar >= 1024, atau >= 768 posisi landscape): produk
  di kiri, keranjang + pembayaran di kanan dan tetap terlihat saat digulir.
- **/cashier, tegak:** produk memenuhi layar; bilah bawah menampilkan jumlah
  item + total dan tombol **Bayar** yang membuka panel keranjang.
- **Kotak produk:** hingga 24 produk berstok tampil tanpa mencari; ketuk untuk
  menambah. Chip kategori dan kotak cari mempersempitnya.
- **Nominal cepat:** "Uang pas" dan pecahan (5/10/20/50/100 ribu) yang cukup
  menutup total.
- **/sales dan /shifts:** di bawah lebar 1024 tiap baris menjadi kartu yang bisa
  diketuk; di atasnya tetap tabel.
- **Tabel lain** digulir ke samping di dalam kotaknya bila lebih lebar dari layar.
- Target sentuh minimal 44 px; input 16 px pada layar sentuh.

## SaaS (banyak pemilik)

- **/m/:token** (publik, tanpa login): pelanggan kedai kopi memindai QR meja,
  mengisi nama dan jumlah menu, lalu Kirim pesanan; bayar di kasir. Menu yang
  punya pilihan dibuka dengan Pilih (harga "mulai Rp ..."): pilihan, catatan, dan
  jumlah; "Tambah dengan pilihan lain" untuk menu yang sama dengan pilihan
  berbeda. Menu lain punya "Beri catatan". Menu yang ikut promo beli X gratis Y
  berlabel "Beli 2 gratis 1"; harganya tetap harga penuh. Promo minimal belanja
  ditulis satu kali di atas menu. "Kedai sedang tutup" tanpa shift
  terbuka, "QR ini tidak berlaku" untuk kode yang salah atau meja nonaktif. Di
  **/cashier** (kedai kopi): chip **Pesanan meja (N)** dengan pilihan dan
  catatannya, Ambil / Tolak, keranjang berlabel "Meja N · Nama", Kembalikan ke
  antrean. Pilihan yang sudah tidak ada disebut saat Ambil.
- **/barista** (kedai kopi; admin atau kasir cabang itu, di menu "Layar
  barista"): pesanan yang sudah dibayar dan berisi menu, paling lama di depan.
  Tiap kartu: nomor antrean (mulai 1 tiap hari per cabang), "Meja N · Nama",
  lama menunggu, menu dengan jumlah, pilihan, dan catatan. **Selesai** sekali
  ketuk; **Kembalikan** di "Baru selesai" (10 terakhir). Penjualan yang dibatalkan
  atau diretur menjadi kartu merah "Dibatalkan" sampai ditekan **Tutup**.
  Berbunyi saat ada pesanan baru ("Nyalakan suara" bila peramban menahannya);
  kartu hilang sendiri 12 jam setelah dibayar. "Antrean N" juga ada di struk,
  setelah bayar di /cashier, dan di detail penjualan.
- **/q/:token** (publik, tanpa login): layar panggilan kedai kopi untuk TV atau HP
  pelanggan. **Siap diambil** (10 menit sejak Selesai, yang terbaru paling besar)
  dan **Sedang dibuat**, hanya nomor antrean dan nomor meja. Berbunyi saat ada
  nomor baru yang siap; di layar lebar ada QR "Pantau dari HP". Link yang salah,
  sudah diganti, atau cabangnya nonaktif: "Link layar ini tidak berlaku." Linknya
  dibuat dan diganti admin di **/admin/stores/:id/screen** (dari Toko, "Layar
  panggilan").
- **/signup** (tamu): daftar bisnis baru -> organisasi berstatus menunggu,
  "Toko Utama", dan akun pemilik. **/signup/pending**: konfirmasi.
- **/platform/organizations** (hanya `superadmin`): daftar organisasi + pemilik,
  filter status, Setujui / Tolak / Tangguhkan / Aktifkan lagi, catatan, dan
  catatan tagihan manual.
- **/platform/monitoring** (hanya `superadmin`): keadaan semua organisasi, hanya
  membaca. Kartu ringkasan, periode 7 atau 30 hari, saringan status, Sepi/Tidur,
  Tagihan, Masalah layanan, dan pencarian nama. Tiap kartu organisasi menampilkan
  keaktifan (Aktif sampai 7 hari, Sepi sampai 30 hari, lalu Tidur, atau Belum
  pernah), tagihan, total omzet dan jumlah transaksi, serta layanan tertahan,
  perlu dikembalikan, menunggu keputusan, dan saldo deposit minus; rincian per
  cabang bisa dibuka. Operator melihat total omzet tiap toko, tidak isi transaksi
  atau data pelanggan.
- **/platform/balances** (hanya `superadmin`): "Saldo usaha", saldo layanan yang
  dibayar di muka tiap usaha, dengan pencarian nama. `/platform/balances/:id`:
  mutasi, Tambah saldo (usaha aktif), dan Koreksi (alasan wajib, boleh sampai
  minus), masing-masing dengan konfirmasi saldo sebelum dan sesudah. Admin usaha
  melihat miliknya di `/admin/service-balance`. Di halaman yang sama pengelola memindahkan usaha ke
  layanan pusat, atau kembali ke akun depositnya sendiri, dengan konfirmasi.
- **/platform/balances/:id/deposits** (hanya `superadmin`): akun deposit yang
  sudah dimiliki sebuah usaha, dan akun yang dipakai tiap tokonya. Tombol Ubah
  membuka form akun: nama, manual atau API, penyedia, kredensial (rahasianya
  tidak pernah ditampilkan lagi), URL callback untuk didaftarkan ke penyedia, dan
  Aktif. Akun baru tidak bisa dibuat; usaha tanpa akun menjual lewat layanan
  pusat.
- **Produk layanan bagi usaha** (`/admin/services`): satu halaman untuk semua
  usaha, berisi produk pengelola. Admin mengatur untungnya, satu per satu atau
  beberapa sekaligus, dan bisa berhenti menjualnya; tanpa untung, produk belum
  dijual. Di layanan pusat, produk yang belum diatur dijual dengan untung bawaan
  pengelola (bila diisi, bertanda "(bawaan)"); yang sudah diatur bisa dicentang
  lalu "Kembalikan ke bawaan". Modalnya harga SBI di daftar pusat untuk usaha yang memakai akun
  depositnya sendiri, dan harga usaha untuk usaha di layanan pusat. Produk lama
  usaha yang kodenya tidak ada di pusat tampil di bagian "Belum ada di daftar
  pusat": tetap dijual dengan harga terakhirnya, hanya bisa dihentikan atau
  dihapus, dan tersambung sendiri begitu pengelola menambahkan kodenya.
- **Layanan pusat bagi usaha**: kasir menjual di `/services` seperti biasa dan
  Saldo usaha terpotong; bila kurang: "Saldo tidak cukup, hubungi admin."
  Koreksi dan tinjauan layanan ini urusan pengelola, bukan admin usaha.
- **Pengajuan isi saldo**: di `/admin/service-balance`, admin usaha mentransfer ke
  rekening pengelola lalu mengirim jumlah dan foto buktinya; statusnya Menunggu,
  Disetujui, Ditolak (dengan alasan), atau Dibatalkan, paling banyak 3 yang
  menunggu. `superadmin` memeriksanya di `/platform/balances` ("Pengajuan (N)",
  juga di judul tab): Setujui dengan jumlah yang masuk, atau Tolak. Rekening
  tujuan (boleh beberapa, dipilih admin di popup) diatur di
  `/platform/balances/account`; tanpa yang aktif, pengajuan tertutup.
- **/platform/services** (hanya `superadmin`): "Layanan pusat", daftar produk
  layanan untuk semua usaha dengan modal, untung pengelola dan harga usaha;
  Perbarui harga menampilkan perubahan dari SBI sebelum disimpan. "Untung bawaan
  usaha" mengatur untung produk yang belum diatur admin usaha, dengan konfirmasi.
  `/platform/services/account`: akun SBI pengelola, saldo terakhirnya di SBI,
  Cek sekarang, dan batas pengingatnya. Bila saldo itu menipis, habis, atau
  tidak bisa dicek satu jam, bilah peringatan tampil di atas semua halaman
  pengelola yang lain, kecuali Profil yang menampilkan saldonya sendiri.
  `/platform/services/copy`: menyalin produk dari satu usaha. Usaha
  hanya melihat harga usahanya, tidak pernah modal atau untung pengelola.
- **/platform/services/transactions** (hanya `superadmin`): "Transaksi" layanan
  pusat semua usaha. "Perlu ditangani (N)": jawaban SBI yang bertentangan dan
  layanan yang diproses 10 menit atau lebih; "Semua": dengan saringan tanggal,
  usaha, status, dan nomor atau kode. Jadikan gagal/berhasil, tandai manual, dan
  Koreksi status selalu lewat popup yang menyebut akibatnya pada Saldo usaha dan
  uang pelanggan. Cek status SBI hanya bertanya, tidak pernah mengirim.
- **/platform/services/reconcile** (hanya `superadmin`): "Rekonsiliasi SBI",
  layanan pusat semua usaha dicocokkan dengan riwayat SBI satu tanggal.
- **/platform/services/profit** (hanya `superadmin`): "Laporan untung", harga
  usaha dikurangi modal SBI dari layanan pusat yang berhasil, per usaha dan per
  kategori, untuk rentang tanggal. Yang tidak ikut dihitung disebut di bawahnya.
- **Saldo menipis**: untuk usaha pada layanan pusat, Beranda admin ("Perlu
  tindakan") dan `/admin/service-balance` memperingatkan bila saldo di bawah
  batas (awalnya Rp 100.000, diubah admin di halaman itu) atau habis.
  `/platform/balances` menandai Menipis dan Habis, dengan saringan "Perlu diisi
  (N)". Kasir tidak melihat saldo.
- **/platform/brands** (hanya `superadmin`): "Awalan nomor", empat angka
  pertama nomor HP untuk tiap brand pulsa/paket data, berlaku untuk semua
  organisasi. Disimpan sekaligus; awalan harus 08xx dan hanya milik satu
  brand. "Kembalikan bawaan" memakai daftar awal lagi.
- **/platform/profile** (hanya `superadmin`): "Profil", dibuka dari menu Akun.
  Data akun, kartu Saldo SBI dengan Cek sekarang (membuka halaman tidak
  menghubungi SBI), ganti nama, dan ganti password. Setelah password diganti,
  perangkat lain harus masuk lagi. Email belum bisa diganti di sini.
- `superadmin` tidak punya menu kasir maupun admin toko; membuka halaman itu
  mengembalikannya ke `/platform/organizations`.
- Semua halaman lain hanya menampilkan data organisasi user yang login.

## Layanan PPOB (Fase 0, tanpa API)

- **/services** (kasir dan admin dengan shift terbuka, di toko yang punya akun
  deposit aktif): pilih produk, isi nomor tujuan, terima uang → status
  *diproses*; setelah diproses di aplikasi penyedia, tandai *berhasil* (token/SN)
  atau *gagal* (alasan, uang dikembalikan). Hanya yang mencatat atau admin yang
  boleh menandai.
- Pulsa dan paket data: nomor tujuan diisi di atas daftar produk; awalan nomor
  memilih brand (Telkomsel, by.U, Indosat, XL, Axis, Tri, Smartfren) dan
  daftar hanya menampilkan produk brand itu. Kasir bisa memilih brand lain,
  "Semua", atau "Lainnya" (produk tanpa brand). Nomor satu brand tidak pernah
  menampilkan produk brand lain: bila brand itu belum punya produk, yang tampil
  produk tanpa brand. Produk yang brand-nya berbeda dengan nomor (dipilih
  lewat "Semua") diberi peringatan merah di panel. Nomor by.U memakai awalan
  Telkomsel, jadi by.U dipilih sendiri. Daftar awalan diatur operator platform
  di `/platform/brands`. Brand produk diatur di form produk
  layanan (otomatis bila produk diambil dari daftar SBI).
- Di ponsel / tablet tegak, /services seperti Kasir: bilah di bawah layar
  menampilkan produk terpilih dan harganya (Bayar / Cek tagihan); panel
  pembayaran naik menutupi daftar saat produk diketuk, dan menutup setelah
  dicatat. Tablet mendatar dan layar lebar: panel di samping.
- Bayar / Catat membuka popup konfirmasi (nomor tujuan, produk, harga, cara bayar);
  transaksi baru dicatat dan dikirim setelah "Ya, bayar" / "Ya, catat". Sama di
  /cashier: Complete Sale membuka popup, penjualan tercatat setelah "Ya, selesaikan".
- Shift tidak bisa ditutup selama masih ada layanan *diproses*.
- **/admin/services**, **/admin/deposits**, **/reports/services**: admin saja.
- Komisi kasir: per kategori persen dari margin atau rupiah per transaksi
  (`/admin/services/commission`, admin), disalin ke transaksi saat dicatat kasir;
  hanya transaksi sukses yang berkomisi. Komisi rupiah dibayar penuh walau margin
  lebih kecil, dan tagihan beberapa bulan tetap satu kali. Kasir melihat miliknya di `/commissions` dan "Komisi shift ini"
  di /services; admin melihat semua kasir di `/reports/commissions`.
  Akun deposit yang dipakai toko dipilih pengelola, bukan di form toko.
- Daftar produk layanan bisa dicari (nama atau kode) dan disaring per kategori.
  Kategori menampilkan operatornya, mis. "Pulsa · Telkomsel".
- Produk layanan punya "Pembulatan harga" (tidak / ke atas 100 / 500 /
  1.000): harga ke pelanggan, termasuk total tagihan, dibulatkan ke atas;
  modal tidak, selisihnya masuk margin.
- Layanan tidak masuk laporan penjualan barang maupun angka di Home.

## Layanan PPOB (Fase 1, lewat API penyedia)

Berlaku bila akun deposit toko bermode **API** (diatur pengelola di
`/platform/balances/:id/deposits`).

- **Tagihan** (satu kategori/tab "Tagihan": PLN, BPJS, PDAM, Telkom, PGN):
  pilih produk → isi ID pelanggan → **Cek tagihan** (ke penyedia) → tampil nama,
  periode, jumlah bulan, tagihan, biaya admin, total → terima uang → **Bayar**.
  Mengubah ID pelanggan setelah cek membatalkan hasil cek; hasil cek berlaku 15
  menit.
- **Jumlah bulan**: untuk produk tagihan yang dicentang "Tanyakan jumlah bulan
  saat cek tagihan", kasir memilih **Jumlah bulan** (1-12) sebelum **Cek
  tagihan**; mengubahnya setelah cek membatalkan hasil cek. Produk tanpa centang
  tidak menanyakan (dianggap 1 bulan, atau sesuai jawaban penyedia). Pada akun
  manual, jumlah tagihan diketik kasir dan tidak ada pilihan bulan.
- **Pulsa, paket data, token PLN**: pilih produk, isi nomor, terima uang →
  **Bayar**. Zahlungs mengirim ke penyedia; tidak ada tombol Berhasil/Gagal.
- **Menunggu penyedia**: transaksi yang belum dijawab tampil di "Sedang
  diproses" dengan tombol **Cek status**. Jawaban penyedia (pengecekan otomatis
  tiap menit atau callback) memperbarui layar tanpa reload. Shift boleh ditutup
  meski masih ada yang menunggu.
- **Perlu dikembalikan**: layanan yang gagal di penyedia muncul di bagian ini
  sampai kasir menekan **Uang sudah dikembalikan**. Bila gagalnya setelah shift
  ditutup, pengembalian tunai dicatat sebagai kas keluar di shift yang sedang
  buka.
- **Struk token PLN** memecah jawaban SBI: token sendiri dengan huruf besar, lalu no. meter,
  nama, tarif/daya dan jumlah kWh. Bentuk jawaban lain tampil apa adanya.
- **Struk tagihan** memuat ID pelanggan, nama, tarif/daya, periode, jumlah bulan,
  stand meter, ref tagihan dan ref penyedia; lalu tagihan, biaya admin (total −
  tagihan) dan total.
- **/admin/deposits** (akun API): **Tes koneksi**, **Ambil saldo dari
  penyedia** (mengisi form pencocokan).
- **`POST /api/ppob/callback/:token`**: dipanggil penyedia, bukan orang;
  tanpa login, diverifikasi dengan token akun dan tanda tangan penyedia.

## Layanan PPOB lewat Smart Biller Indonesia (SBI)

- **Token PLN** (akun API), per produk:
  - **Cek pelanggan dulu** (bawaan): pilih produk → isi nomor meter → **Cek
    pelanggan** → tampil nama dan tarif/daya → terima uang → **Bayar**. Tanpa cek
    pelanggan, token tidak bisa dibayar.
  - **Langsung** (centang "Cek pelanggan dulu" dimatikan di form produk): seperti
    pulsa, isi nomor meter → terima uang → **Bayar**.
- **Kartu tagihan**: tagihan, admin penyedia, tambahan toko (biaya tambahan
  per bulan yang diatur admin), total.
- **Perlu ditinjau**: bila SBI menjawab bertentangan dengan status transaksi
  (refund setelah berhasil, atau berhasil setelah gagal), status tidak berubah
  sendiri. Kasir melihat tanda "Perlu ditinjau" di riwayat; admin memutuskan di
  halaman akun deposit: **Batalkan dan kembalikan uang** (masuk Perlu
  dikembalikan), **Jadikan berhasil** (untuk yang gagal tapi ternyata terlayani;
  selama ditinjau, uangnya belum boleh dikembalikan) atau **Tetap berhasil /
  Tetap gagal**.
- **/platform/balances/:id/deposits/:account_id** (penyedia SBI): Member ID,
  PIN, Password; URL callback `…/api/ppob/callback` untuk didaftarkan di SBI.
  Di **/admin/deposits**, Tes koneksi dan Ambil saldo memakai saldo SBI.
- **/admin/deposits/:id/reconcile** (admin saja, akun api SBI): pilih tanggal
  lalu **Cocokkan**; riwayat SBI hari itu baru diambil saat tombol ditekan.
  Golongan, yang berbahaya dulu: Bertentangan dan Hanya di SBI (merah); Belum
  final di Zahlungs, Hanya di Zahlungs, Belum final di SBI dan Selisih modal
  (kuning); Cocok (hijau). Chip golongan menyaring daftar (awalnya semua yang
  perlu tindakan; chip Cocok menampilkan yang cocok; chip berjumlah 0 tidak bisa
  diklik). Ringkasan: jumlah per golongan, total selisih modal, potongan tanpa
  transaksi Zahlungs. Setiap baris punya petunjuk, sorotan status yang berbeda,
  "selisih ±Rp" bila modal berbeda, dan satu tombol utama: **Ikuti SBI** /
  **Cek status** menanyakan status ke SBI untuk satu layanan, tidak pernah
  mengirim pembayaran; pada baris Bertentangan tombol utamanya **Koreksi status**
  (tanpa menanyai SBI) dan **Cek status SBI** di sebelahnya (jawaban yang
  bertentangan masuk Perlu ditinjau di halaman akun deposit). Admin juga bisa
  **Koreksi status** dari baris lain.
- **Koreksi status** (admin, di Riwayat layanan dan Rekonsiliasi): status final
  berhasil → gagal (uang masuk Perlu dikembalikan, juga untuk layanan manual)
  atau gagal → berhasil (hanya bila uangnya belum dikembalikan; SN opsional).
  Alasan wajib (maks. 200 karakter); kartu riwayat menampilkan "Dikoreksi
  {admin}, {waktu}: {alasan}". SBI tidak ditanya; jawaban SBI yang bertentangan
  sesudahnya masuk Perlu ditinjau.
- **/admin/services**: kode, nama, modal dan kategori dari pengelola
  (`/platform/services`, yang punya **Cari di daftar SBI** dan **Perbarui
  harga**). Untuk tagihan, admin usaha mengisi **Biaya per bulan** di atas total
  SBI. Tanda **Gangguan / Kosong / Tidak tersedia** (tidak bisa dijual lewat
  akun API) dan **Modal SBI naik** (SBI memotong lebih dari modal di daftar;
  hilang setelah pengelola memperbarui harga).
- **`POST /api/ppob/callback`** (tanpa token): callback SBI, dikenali dari
  `ref_1`, dipercaya hanya dengan header `rqid` (password akun) dari IP SBI.
