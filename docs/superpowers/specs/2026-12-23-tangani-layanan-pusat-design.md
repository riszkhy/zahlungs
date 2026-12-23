# Menangani layanan pusat (tahap 3b layanan terpusat) — desain

Tanggal: 2026-12-23 · Status: disetujui 2026-12-23 · Branch `feat/tangani-layanan-pusat`

## Latar belakang

Sejak tahap 3a, usaha bisa menjual lewat akun SBI pusat. Admin usaha sengaja
tidak bisa mengoreksi, meninjau, atau menandai layanan itu, dan pengelola belum
punya layar untuk melakukannya. Layanan yang jawabannya bertentangan atau
menggantung karena itu belum bisa diputuskan siapa pun.

## Tujuan

1. Pengelola melihat semua layanan pusat yang bermasalah, dari semua usaha, di
   satu tempat, dan memutuskannya dari sana.
2. Setiap perubahan status menggerakkan Saldo usaha tepat sekali.
3. Pengelola mencocokkan layanan pusat dengan riwayat SBI per tanggal.
4. Modal, untung, dan pesan asli SBI tetap tidak terlihat oleh usaha.

Setelah tahap ini, usaha sungguhan boleh dipindahkan, asalkan SBI mengizinkan
penjualan ulang lewat satu akun.

Di luar cakupan: peringatan saldo menipis dan laporan keuntungan (tahap 4),
pengiriman ulang pembayaran, pencocokan otomatis terjadwal, menyimpan hasil
rekonsiliasi, dan ekspor.

## Yang dilihat tiap peran

### Pengelola

Halaman Layanan pusat mendapat tombol **Transaksi**, dengan angka bila ada yang
perlu ditangani. Halamannya punya tiga bagian:

**1. Perlu ditangani** (bagian yang terbuka pertama)

```
Bertentangan   Toko Contoh · Pulsa Contoh 10.000 · 081200000000
               Zahlungs: Berhasil   SBI: refund
               [Jadikan gagal]  [Biarkan berhasil]

Terlalu lama   Kedai Contoh · Token Contoh 20.000 · diproses 14 menit
               [Cek status SBI]  [Tandai berhasil]  [Tandai gagal]
```

- *Bertentangan*: jawaban SBI berlawanan dengan status akhir di Zahlungs.
- *Terlalu lama*: masih diproses 10 menit atau lebih sejak dicatat.
- Bertentangan di atas; di tiap golongan yang paling lama menunggu di atas.
- Bila kosong: "Tidak ada yang perlu ditangani."

**2. Semua**: seluruh layanan pusat, terbaru di atas, per halaman. Saringan:
tanggal, usaha, status, dan cari (nomor atau kode). Baris menampilkan usaha,
toko, produk, nomor pelanggan, waktu, status, harga usaha, modal SBI, dan pesan
asli SBI. Yang sudah final punya tombol **Koreksi status** bila boleh dikoreksi.

**3. Rekonsiliasi SBI**: pilih tanggal, tekan **Cocokkan**. Tampilannya sama
dengan rekonsiliasi akun deposit yang ada, ditambah nama usaha di tiap baris.
SBI hanya ditanya saat tombol ditekan.

Setiap tombol yang mengubah status membuka popup yang menyebut usaha, produk,
nomor, perubahan statusnya, dan akibatnya pada uang:

- menjadi gagal: "Saldo usaha Rp 10.400 kembali ke Toko Contoh. Uang pelanggan
  Rp 12.000 menunggu dikembalikan kasir."
- menjadi berhasil: "Saldo usaha Toko Contoh dipotong Rp 10.400 lagi." Bila
  saldonya akan minus, popup menyebutkannya.

Untuk layanan yang masih diproses, saldo sudah terpotong. Menandainya berhasil
tidak memotong lagi, dan popup menyebut "Saldo usaha tidak berubah."

### Admin usaha

- Riwayat layanan: "Dikoreksi pengelola Zahlungs, 23 Des 10:15: alasan". Nama
  orangnya tidak ditampilkan.
- `/admin/service-balance`: mutasi "Layanan" atau "Layanan gagal" seperti
  sekarang.
- Tetap tidak bisa mengoreksi, meninjau, atau menandai layanan pusat.

### Kasir

Tidak ada layar baru. Layanan yang dijadikan gagal muncul di "Perlu
dikembalikan" dan dikembalikan seperti biasa.

## Aturan

1. **Menjadi gagal** (tinjauan, koreksi, atau tanda manual): status dan saldo
   berubah bersama, atau tidak sama sekali. Uang pelanggan menunggu kasir.
2. **Gagal menjadi berhasil:** saldo dipotong lagi, walaupun menjadi minus,
   karena layanannya memang diterima pelanggan.
3. **Uang pelanggan sudah dikembalikan:** tidak bisa dijadikan berhasil. Pada
   tinjauan yang tersisa hanya "Biarkan gagal". Bila SBI tetap memotong,
   kerugiannya di pengelola; pengelola bisa mengoreksi saldo usaha secara
   terpisah.
4. **Tandai manual** hanya untuk layanan yang sudah 10 menit atau lebih
   diproses. SN boleh kosong; alasan gagal wajib.
5. **Tidak ada tombol di halaman ini yang mengirim pembayaran.** "Cek status
   SBI" hanya bertanya. Layanan yang belum terkirim tidak punya tombol itu;
   pengirimannya tetap diurus pemeriksa otomatis.
6. Setelah ditandai manual, jawaban SBI yang datang kemudian dan berlawanan
   masuk ke Bertentangan, tidak mengubah status sendiri.
7. **Alasan** koreksi 1 sampai 200 karakter, wajib, dan terlihat oleh usaha.
   Di kolomnya tertulis "Terlihat oleh usaha".
8. **Yang dalam tinjauan** tidak bisa dikoreksi atau dikembalikan uangnya
   sebelum diputuskan, seperti sekarang.
9. **Status diperiksa lagi saat disimpan.** Bila sudah berubah (tab lain, SBI,
   kasir), tidak ada yang berubah dan pesannya "Status transaksi sudah berubah."
10. **Bila SBI menjawab berhasil** pada layanan yang sudah gagal, modal yang
    dipotong SBI ikut dicatat, supaya laporan tahap 4 benar.
11. Semua aturan ini mengikuti sumber transaksinya, bukan setelan usahanya
    sekarang. Layanan pusat milik usaha yang sudah kembali ke akun sendiri, atau
    yang ditangguhkan, tetap bisa ditangani.
12. Hanya superadmin, dan perannya dibaca dari database. Pengelola tidak bisa
    menyentuh layanan akun sendiri milik usaha lewat halaman ini.
13. Nomor pelanggan hanya terlihat untuk layanan pusat. Monitoring tidak berubah.

## Rekonsiliasi

- Cakupannya semua layanan pusat dari semua usaha pada satu tanggal (WIB), dan
  layanan pusat lain yang kodenya ada di riwayat SBI hari itu.
- Golongannya sama dengan yang ada: Bertentangan, Hanya di SBI, Belum final di
  Zahlungs, Hanya di Zahlungs, Belum final di SBI, Selisih modal, Cocok.
- "Modal" yang dibandingkan adalah modal SBI yang dicatat pada transaksi, bukan
  harga usaha. Bila belum tercatat, barisnya masuk Selisih modal dengan modal
  Zahlungs "-". "Cek status SBI" pada baris Selisih modal menyamakan modal yang
  dicatat dengan jawaban SBI; saldo usaha tidak berubah.
- Golongan baru **Lewat akun usaha** (netral): riwayat SBI yang kodenya milik
  layanan sebuah usaha lewat akun depositnya sendiri. Ini terjadi bila akun SBI
  yang sama dipakai di dua tempat. Barisnya hanya memuat kode dan data dari SBI,
  tanpa tombol, dan tidak dihitung sebagai potongan tanpa transaksi.
- Laporan yang tidak lengkap tidak ditampilkan. Tidak ada yang disimpan.
- Akun SBI pusat belum diisi: "Isi akun SBI dulu."

## Pilihan yang dipertimbangkan

| Pilihan | Kelebihan | Kekurangan |
|---|---|---|
| **A. Satu halaman Transaksi di Layanan pusat** (dipilih 2026-12-23) | Masalah semua usaha terkumpul | Ada halaman baru |
| B. Di halaman saldo tiap usaha | Dekat dengan mutasinya | Harus dibuka satu per satu, mudah terlewat |
| C. Halaman admin usaha dipakai bersama | Halaman baru paling sedikit | Aturan dua peran tercampur, modal pengelola lebih berisiko terlihat |

## Rancangan teknis

- **Tanpa tabel dan tanpa migrasi.** Semua kolom yang dibutuhkan sudah ada.
- **Modul baru** `Zahlungs.Services.CentralDesk` (pintu pengelola): daftar yang
  perlu ditangani dan jumlahnya, daftar semua, tinjauan, tanda manual, koreksi,
  cek ulang, rekonsiliasi. Setiap fungsi menerima superadmin dan memilih hanya
  `source == "central"`.
- **Aturan perubahan status tetap satu.** Isi tinjauan, koreksi, dan tanda
  manual yang ada di `Services` dipakai bersama; yang berbeda hanya siapa yang
  boleh. Fungsi untuk admin usaha tetap menjawab `:central`.
- **Saldo** lewat `ServiceWallets.follow/2`, dipanggil terakhir dalam transaksi
  database yang sama, dengan pengulangan otomatis saat berebut. Perubahan
  disiarkan setelah tersimpan, ke toko dan ke halaman saldo.
- **`Services.Reconciliation`** dibuat menerima sumber layanan: satu akun
  deposit seperti sekarang, atau semua layanan pusat. Perbandingannya tetap satu.
- **Kolom rahasia** (`provider_cost`, `provider_note`) hanya dibaca oleh modul
  baru ini.
- **Halaman:** `/platform/services/transactions` (Perlu ditangani dan Semua) dan
  `/platform/services/reconcile`. Tampilan MD3. Baris dan golongan rekonsiliasi
  dipakai bersama dengan halaman admin usaha.
- Daftar "Perlu ditangani" memperbarui diri saat ada perubahan, dan setiap menit
  untuk yang menjadi terlalu lama.

## Tes

- Setiap jalan (tinjauan, koreksi, tanda manual) dan setiap arah: status, saldo,
  mutasi, kas shift, dan "Perlu dikembalikan". Jumlah mutasi satu layanan selalu
  harga usahanya atau nol.
- Saldo menjadi minus saat gagal menjadi berhasil; uang yang sudah dikembalikan
  ditolak.
- Ditolak: admin usaha, kasir, superadmin yang perannya sudah dicabut, dan
  layanan akun sendiri lewat modul baru.
- Usaha yang sudah kembali ke akun sendiri dan usaha yang ditangguhkan.
- **Bersamaan, dengan koneksi database sungguhan:** koreksi dan jawaban SBI
  sekaligus; koreksi menjadi berhasil bersamaan dengan kasir mengembalikan uang;
  dua klik koreksi.
- Kerahasiaan: modal, pesan asli SBI, dan nama pengelola tidak ada di halaman
  usaha.
- Rekonsiliasi: semua golongan, termasuk "Lewat akun usaha", dan modal yang
  dibandingkan adalah modal SBI.
- Tes layanan yang ada tetap lulus. Tes tidak pernah memanggil SBI.
