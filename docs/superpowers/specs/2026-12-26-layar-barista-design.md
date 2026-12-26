# Layar barista (kedai kopi, tahap 3) — desain

Tanggal: 2026-12-26 · Status: disetujui 2026-12-26 · Branch `feat/layar-barista`

## Latar belakang

Setelah dibayar, pesanan sampai ke barista lewat struk atau lewat kasir yang
menyebutkannya. Struk bisa tercecer, dan kasir harus berhenti melayani. Pesanan
dari QR meja punya nomor meja dan nama, tetapi pembeli yang langsung ke kasir
tidak punya penanda apa pun, jadi minuman yang sudah jadi tidak jelas milik siapa.

## Tujuan

1. Barista melihat apa yang harus dibuat, lengkap dengan pilihan dan catatan,
   begitu penjualan tercatat, tanpa bertanya ke kasir.
2. Tiap pesanan punya nomor yang sama di layar, di struk, dan di layar kasir.
3. Barista menandai pesanan selesai dengan satu ketukan.

Di luar cakupan: tiket cetak, layar panggilan pelanggan, status pesanan di HP
pelanggan, centang per minuman, tahap "dibuat/siap/diambil", laporan lama
pembuatan, peran pengguna baru, nama pembeli di kasir, menjaga layar tablet
tetap menyala (diatur di tablet), dan toko ritel.

Yang tidak boleh terjadi:

- Penjualan gagal, atau tertunda terasa, karena layar barista.
- Penjualan tercatat tetapi pesanannya tidak muncul di layar.
- Barista mengerjakan pesanan yang sudah dibatalkan tanpa tahu.
- Pesanan satu cabang terlihat di cabang atau organisasi lain.
- Toko ritel melihat perubahan apa pun di kasir, struk, atau menu.

## Pendekatan

- **A. Satu kartu per pesanan, sekali ketuk Selesai** ← dipilih pemilik produk
  (2026-12-26). Paling cepat, cocok untuk satu atau dua barista.
- B. Centang per minuman: berguna bila satu pesanan dibagi beberapa orang, tetapi
  lebih banyak ketukan.
- C. Bertahap (dibuat, siap, diambil): dasar layar panggilan pelanggan, terlalu
  banyak langkah untuk sekarang.

Penyimpanannya: tabel tersendiri yang menunjuk ke penjualan, bukan kolom baru di
`sales`. Tabel penjualan dipakai semua toko dan laporan, dan tidak perlu tahu soal
antrean. Isi kartu dibaca dari penjualan, tidak disalin.

## Yang diputuskan pemilik produk

1. Pesanan muncul begitu **dibayar**; hanya **Menu** yang tampil.
2. Nomor antrean mulai dari 1 tiap hari, per cabang kedai; tercetak di struk dan
   tampil di kasir setelah bayar.
3. Penjualan yang dibatalkan atau diretur membuat kartunya merah "Dibatalkan"
   sampai ditutup barista.
4. Kartu yang salah ketuk bisa dikembalikan; kartu yang terlupa hilang sendiri
   setelah 12 jam.
5. Dibuka dari menu, khusus cabang kedai, dengan akun admin atau kasir. Tablet
   barista memakai akun kasir tersendiri.

## Rancangan

### Data

Satu migrasi, dua tabel per cabang, tanpa `organization_id` seperti tabel
per-cabang lain:

- `barista_orders`: `store_id`, `sale_id` (unik), `number`, `day` (tanggal lokal
  cabang), `status` (`waiting` | `done`), `done_at`, `done_by_id`, timestamps.
  Indeks `[store_id, status, inserted_at]`.
- `barista_counters`: satu baris per cabang, `store_id` (unik), `day`, `last`.

### Masuk antrean

- `Sales.create_sale/3` membuat barisnya di **transaksi penjualan itu sendiri**,
  sebagai langkah terakhir, bila penjualan punya sedikitnya satu Menu. Menu hanya
  bisa dijual di cabang kedai, jadi toko ritel tidak pernah punya baris. Penjualan
  Piutang dan pesanan meja ikut, karena keduanya penjualan biasa.
- Nomor diambil dari `barista_counters`: hari yang sama → `last + 1`, hari lain →
  1. Nomor penjualan yang batal tidak dipakai lagi.
- Dua kasir satu cabang yang membayar bersamaan berebut baris itu, dan database
  ini menolak yang kedua (galat 1020). Karena itu `create_sale/3` dijalankan lewat
  `Repo.retry_transaction/1`, yang mengulang seluruh transaksi dengan data baru.
  Tidak boleh ada penjualan atau stok yang tercatat dua kali.
- Setelah tersimpan, `Zahlungs.Barista` menyiarkan
  `{:barista_changed, store_id}` di `"barista:store:<id>"`; begitu juga setelah
  retur dan pembatalan.

### Halaman `/barista`

Untuk pengguna yang masuk (admin atau kasir), cabangnya dari scope, tidak pernah
dari parameter. Admin yang sedang memilih "Semua toko" diminta memilih satu
cabang; cabang ritel mendapat keterangan bahwa halaman ini untuk kedai kopi.

- **Kartu**, paling lama di depan: nomor besar, "Meja N · Nama" bila dari meja,
  sudah berapa menit, lalu tiap Menu dengan jumlah, pilihan, dan catatannya. Bila
  penjualan juga berisi Barang, Barangnya tidak ditampilkan. Tombol **Selesai**.
- **Dibatalkan:** kartu yang masih menunggu lalu penjualannya dibatalkan atau
  diretur menjadi merah bertulisan "Dibatalkan", tombolnya **Tutup**.
- **Baru selesai:** sampai 10 pesanan terakhir dengan nomor dan isinya, masing-
  masing dengan **Kembalikan**. Pesanan yang penjualannya sudah batal tidak bisa
  dikembalikan dan tidak ditampilkan di sini.
- Hanya pesanan 12 jam terakhir yang ditampilkan, dihitung dari waktu bayar, jadi
  shift malam yang lewat tengah malam tetap utuh. Tutup shift tidak menghapus
  kartu: pesanan yang sudah dibayar tetap harus dibuat.
- **Langsung berubah** di semua tablet cabang itu. Dua barista menekan Selesai
  untuk kartu yang sama: yang kedua tidak mengubah apa pun dan tidak melihat galat.
- **Bunyi** saat ada kartu baru, tidak saat kartu dikembalikan atau halaman
  dibuka. Peramban menahan bunyi sampai layar disentuh, jadi selama belum bisa
  berbunyi ada tombol "Nyalakan suara".
- **Ketukan ganda:** kartu yang selesai pergi dan kartu berikutnya menempati
  tempatnya, jadi ketukan dalam 0,4 detik setelah kartu bergeser diabaikan, juga
  bila tablet lain yang menggesernya.
- **Sambungan putus:** tampil "Terputus, menyambung lagi…", supaya daftar lama
  tidak disangka kosong dari pesanan baru. Setelah tersambung, daftar dimuat ulang.
- Judul halaman memuat jumlah yang menunggu. Tanpa pesanan: "Belum ada pesanan."

### Tempat lain yang berubah (cabang kedai saja)

- Struk cetak, popup setelah bayar di kasir, dan detail penjualan: "Antrean N",
  besar di struk. Penjualan lama dan yang hanya berisi Barang tidak punya nomor,
  dan tampil seperti sekarang.
- Menu (kelompok Kasir): "Layar barista", bagi kasir cabang kedai dan admin yang
  organisasinya punya cabang kedai. Beranda kasir kedai mendapat pintasannya.

### Letak kode

- `Zahlungs.Barista`: `subscribe/1`, `list(scope)` → menunggu dan baru selesai,
  `finish(user, scope, id)`, `undo(user, scope, id)`, `changed/1`, dan `enqueue`
  yang dipakai `Sales` di dalam transaksinya. Nomor ada di `barista_orders`,
  dibaca penjualan lewat relasi.
- `ZahlungsWeb.BaristaLive`, gaya MD3, memakai `Hooks.Beeper` yang sudah ada.

## Keadaan yang harus diuji

- Dua kasir membayar bersamaan: dua nomor berbeda, masing-masing satu penjualan,
  stok berkurang sekali. Diuji dengan transaksi sungguhan, bukan di sandbox.
- Penjualan gagal (stok kurang, uang kurang, pilihan berubah): tidak ada kartu dan
  nomor tidak terpakai.
- Pergantian hari menurut jam cabang, bukan UTC.
- Cabang lain dan organisasi lain: tidak terlihat, dan id-nya di event ditolak.
- Retur dan pembatalan sebelum dan sesudah Selesai.
- Toko ritel dan penjualan Barang saja: tidak ada baris, struk sama persis.

## Peluncuran

Satu migrasi (dua tabel baru, tidak menyentuh tabel lama). Kedai yang tidak
memakai layar ini hanya melihat nomor antrean di struknya.
