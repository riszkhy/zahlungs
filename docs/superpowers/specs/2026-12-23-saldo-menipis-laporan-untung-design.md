# Saldo menipis dan laporan untung (tahap 4 layanan terpusat) — desain

Tanggal: 2026-12-23 · Status: disetujui 2026-12-23 · Branch `feat/saldo-menipis-laporan-untung`

## Latar belakang

Usaha yang memakai layanan pusat membayar di muka lewat Saldo usaha. Saldo yang
habis baru ketahuan saat kasir ditolak di depan pelanggan. Pengelola sendiri
belum bisa melihat berapa untungnya dari layanan pusat, padahal harga usaha dan
modal SBI sudah tercatat di tiap layanan.

## Tujuan

1. Admin usaha tahu saldonya menipis sebelum kasir ditolak, dan langsung bisa
   mengajukan isi saldo.
2. Pengelola melihat usaha mana yang saldonya menipis atau habis.
3. Pengelola melihat untung layanan pusat untuk rentang tanggal apa pun, per
   usaha dan per kategori.

Di luar cakupan: kirim WhatsApp atau email, ekspor, grafik, perkiraan hari
sampai habis, peringatan saldo pengelola sendiri di SBI, dan menyimpan ringkasan
untung.

Yang tidak boleh terjadi: modal atau untung pengelola terlihat oleh usaha, dan
untung tampak lebih besar daripada yang tercatat.

## Pendekatan

**Kapan saldo disebut menipis**

- **A. Batas rupiah per usaha (dipilih).** Mudah dipahami dan bisa ditebak.
  Perlu disesuaikan bila usaha makin ramai.
- B. Perkiraan hari dari pemakaian rata-rata. Menyesuaikan sendiri, tetapi
  meleset untuk usaha baru dan penjualan yang naik turun.
- C. Keduanya. Admin sulit tahu kenapa ia diperingatkan.

**Laporan** dihitung dari transaksi saat dibuka, bukan dari ringkasan yang
disimpan, supaya koreksi langsung ikut terbaca. Jumlah kuerinya tetap berapa pun
banyaknya usaha.

## Peringatan saldo

### Aturan

| Tanda | Syarat |
|---|---|
| Habis | saldo 0 atau minus |
| Menipis | saldo di atas 0 dan di bawah batas |
| (tidak ada) | selain itu, atau usaha tidak memakai layanan pusat |

- Batas milik tiap usaha: rupiah bulat, 0 sampai 1.000.000.000, bawaan
  Rp 100.000, juga untuk usaha yang sudah ada.
- Batas 0 berarti hanya tanda Habis yang bisa muncul.
- Batas hanya untuk peringatan. Penjualan tetap ditolak hanya bila saldo kurang
  dari harga usaha, seperti sekarang.

### Admin usaha

- **Beranda**, di daftar yang perlu ditindak: "Saldo layanan menipis: Rp 80.000"
  atau "Saldo layanan habis: −Rp 5.000", membuka `/admin/service-balance`.
  Muncul di toko mana pun yang dipilih, karena saldo milik usaha.
- **Saldo layanan** (`/admin/service-balance`): peringatan di bawah angka saldo,
  dan baris "Ingatkan bila di bawah Rp 100.000 · Ubah". Ubah membuka popup
  dengan satu isian. Baris dan peringatan hanya ada untuk usaha pada layanan
  pusat. Peringatan mengikuti saldo langsung selagi halaman terbuka.
- Bila ada pengajuan yang menunggu, peringatan di halaman ini menambahkan
  "Pengajuan isi saldo sedang diperiksa."

Yang mengubah batas harus admin usaha itu, menurut peran di database. Usahanya
diambil dari pengguna yang masuk, tidak pernah dari isian.

### Pengelola

- **Saldo usaha** (`/platform/balances`): tanda Menipis atau Habis di baris usaha,
  dan saringan "Perlu diisi (N)" yang menampilkan yang bertanda saja, saldo
  terkecil di atas. Pencarian nama tetap berlaku bersama saringan. N menghitung
  semua usaha aktif yang bertanda, tidak tergantung pencarian.
- Halaman satu usaha menampilkan tanda dan batasnya. Pengelola tidak mengubah
  batas; itu keputusan usaha.
- Usaha yang tidak aktif tidak ditandai, karena saldonya tidak bisa ditambah.

### Kasir

Tidak berubah: tidak melihat saldo, dan membaca "Saldo tidak cukup, hubungi
admin." saat saldo kurang.

## Laporan untung

Halaman baru `/platform/services/profit`, dibuka dari tombol "Laporan untung" di
Layanan pusat. Hanya superadmin, menurut peran di database.

```
Laporan untung      Dari [1 Des 2026]  Sampai [23 Des 2026]

Harga usaha       Modal SBI         Untung
Rp 5.200.000      Rp 5.050.000      Rp 150.000        200 transaksi

Per usaha         Transaksi   Harga usaha   Modal SBI   Untung
Toko Contoh             120     3.100.000   3.010.000   90.000
Kedai Contoh             80     2.100.000   2.040.000   60.000

Per kategori      Transaksi   Harga usaha   Modal SBI   Untung
Pulsa                   150     …

! 2 transaksi belum tercatat modalnya, tidak dihitung.
! 1 layanan digagalkan lewat keputusan Anda. Bila SBI tetap memotong, rugi
  sampai Rp 10.150.
! 1 layanan masih bertentangan dengan jawaban SBI, angka bisa berubah.
```

### Aturan hitungan

- Dihitung: layanan pusat (`source` "central") yang **berhasil**, menurut tanggal
  dicatat, dalam zona waktu bawaan. Termasuk usaha yang sudah kembali ke akun
  sendiri atau ditangguhkan.
- Untung = harga usaha (`cost`) − modal SBI (`provider_cost`). Boleh minus,
  ditampilkan merah.
- Berhasil tanpa modal tercatat: tidak masuk angka mana pun, hanya jumlahnya
  disebut.
- **Digagalkan lewat keputusan**: gagal, dan pernah ditinjau, dikoreksi, atau
  ditandai dengan tangan. Jumlah dan total modalnya disebut terpisah dan tidak
  mengurangi untung, karena hanya riwayat SBI yang tahu apakah uangnya dipotong.
  Barisnya memberi tautan ke Rekonsiliasi SBI.
- **Masih bertentangan**: berhasil atau gagal dengan tinjauan yang belum
  diputuskan. Yang berhasil tetap dihitung. Barisnya memberi tautan ke
  Transaksi.
- Koreksi saldo dan isi saldo tidak termasuk: itu bukan penjualan.
- Keuntungan usaha sendiri (harga jual ke pelanggan) tidak ditampilkan.

### Perilaku halaman

- Awalnya bulan ini sampai hari ini. Rentang disimpan di alamat halaman, jadi
  muat ulang tidak mengubahnya.
- Tanggal salah atau terbalik: "Pilih rentang tanggal yang valid.", tanpa angka.
- Kosong: "Belum ada layanan berhasil pada rentang ini." Catatan di bawah tetap
  tampil bila ada.
- Usaha dan kategori diurutkan dari untung terbesar.
- Di layar ponsel tiap baris menjadi kartu, tanpa geser ke samping.

## Data

Satu migrasi: `organizations.low_balance_limit`, desimal 15,2, wajib, bawaan
100000. Bisa dibatalkan. Tidak ada tabel baru dan tidak ada data lama yang
diubah.

## Letak kode (untuk pelaksana)

- `Zahlungs.ServiceWallets`: aturan tanda di satu fungsi murni, dipakai Beranda,
  halaman admin, dan halaman pengelola; membaca dan mengubah batas.
- `Zahlungs.Services.CentralProfit`: laporan, satu pintu, memeriksa superadmin.
  Dipisah dari `CentralDesk`, yang mengurus keputusan per layanan.
- `Home.admin_overview/2` mendapat bagian saldo. Beranda kasir tidak memakainya.

## Pengujian

- Tanda: tepat di batas, satu rupiah di bawah, 0, minus, batas 0, usaha akun
  sendiri.
- Batas: ditolak untuk kasir, admin usaha lain, minus, pecahan, dan terlalu
  besar; satu usaha tidak mengubah usaha lain.
- Saringan pengelola bersama pencarian, dan jumlah N.
- Laporan: beberapa usaha dan kategori, batas hari zona waktu, modal kosong,
  untung minus, digagalkan lewat tiap jalur (tinjau, koreksi, tandai), gagal
  biasa dari SBI tidak disebut, layanan akun sendiri tidak ikut.
- Koreksi yang dibuat pengelola langsung mengubah laporan.
- Kerahasiaan: halaman laporan menolak admin usaha dan kasir; modal dan untung
  tidak muncul di halaman usaha.

## Keputusan yang diambil saat menulis

- Batas berlaku per usaha, bukan per toko, karena saldonya satu.
- Tanda Habis dipisah dari Menipis, supaya yang sudah ditolak penjualannya
  terlihat lebih mendesak.
- Batas diatur usaha sendiri, bukan pengelola.
- Tidak ada pemberitahuan di layar kasir.
