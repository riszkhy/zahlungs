# Produk layanan usaha mengikuti daftar pusat — desain

Tanggal: 2026-12-26 · Status: disetujui 2026-12-27 · Branch `feat/produk-ikut-pusat`

## Latar belakang

Usaha yang memakai akun depositnya sendiri mengetik sendiri produk layanannya:
nama, kode SBI, modal, untung. Pengelola Zahlungs sudah punya daftar produk pusat
yang sama. Dua daftar itu berjalan sendiri-sendiri dan mulai berbeda: hampir semua
produk usaha ada juga di daftar pusat dengan kode yang sama, tetapi sebagian
modalnya sudah tidak sama.

Akun deposit sudah dipindahkan ke pengelola. Produknya belum.

## Tujuan

1. Satu daftar produk, dirawat pengelola. Nama, kode, kategori, operator, modal,
   dan status gangguan di semua usaha ikut berubah saat pengelola mengubahnya.
2. Admin usaha hanya mengatur untung dan memilih produk yang dijual.
3. Halaman Produk layanan sama untuk semua usaha.

Di luar cakupan: memindahkan usaha ke layanan pusat (tombolnya sudah ada, menunggu
izin SBI), Perbarui harga otomatis tiap hari, dan harga berbeda per usaha.

Yang tidak boleh terjadi:

- Harga jual berubah tanpa ada yang tahu saat fitur ini dipasang.
- Produk yang sekarang dijual tiba-tiba hilang dari kasir.
- Riwayat, komisi, atau laporan layanan lama berubah.
- Pembayaran berpindah akun: tetap lewat akun deposit usaha itu.

## Pendekatan

- **A. Usaha menyimpan untungnya saja, sisanya dibaca dari daftar pusat** ← dipilih.
  Cara ini sudah dipakai usaha yang memakai layanan pusat, jadi tidak mungkin
  berbeda, dan untung yang sudah diatur tetap berlaku bila usaha itu kelak dipindah
  ke layanan pusat.
- B. Perubahan di pusat disalin ke produk tiap usaha: kode lama lebih sedikit
  berubah, tetapi salinan bisa tertinggal, yaitu masalah yang sekarang terjadi.

Pemilik produk memutuskan (2026-12-26): usaha tidak lagi mengetik produk sendiri;
hanya untung dan pilihan yang dijual; pembayaran tetap lewat akun deposit usaha.

## Rancangan

### Modal

| Usaha memakai | Modal yang tampil dan dihitung |
|---|---|
| Akun deposit sendiri | Harga SBI di daftar pusat, tanpa untung pengelola |
| Layanan pusat | Harga usaha (harga SBI + untung pengelola), seperti sekarang |

- Harga jual = modal + untung usaha, dibulatkan ke atas sesuai pilihannya. Modal
  naik di pusat, harga jual ikut naik.
- Setelah SBI menjawab, transaksi tetap mencatat biaya yang benar-benar ditagih.
  Bila lebih mahal dari daftar, produknya bertanda "Modal SBI naik" seperti
  sekarang.
- Tagihan: pelanggan membayar total dari SBI + biaya usaha per bulan. Untung
  pengelola tidak ikut dihitung selama usaha memakai akunnya sendiri.

### Halaman Produk layanan (`/admin/services`)

Halaman yang sekarang dipakai usaha layanan pusat menjadi satu-satunya: cari nama
atau kode, saring kategori, centang beberapa produk lalu Atur untung sekaligus,
Berhenti jual / Jual lagi, dan Export Excel.

- Judul kolom menyesuaikan: "Modal" atau "Harga usaha".
- Produk yang belum diatur untungnya tidak muncul di kasir, juga produk baru yang
  ditambahkan pengelola.
- Hilang dari halaman usaha: Produk baru, Ubah nama/kode/modal, cari di daftar SBI,
  dan Perbarui dari SBI. Semuanya dikerjakan pengelola di Layanan pusat.

### Produk lama yang tidak ada di pusat

Tetap dijual dengan harga terakhirnya. Di bawah daftar ada bagian "Belum ada di
daftar pusat" dengan **Berhenti jual** (atau Jual lagi) dan **Hapus**, tanpa mengubah harga. Begitu
pengelola menambahkan kode yang sama (Produk baru atau Salin dari usaha), produk itu
otomatis tersambung dengan untung yang sudah ada.

### Pemindahan data

Satu migrasi menyambungkan produk usaha ke produk pusat yang **kode SBI-nya sama**,
di semua usaha:

- Baris produknya tetap yang lama, jadi riwayat dan pengecekan yang berjalan utuh.
  Untung, pembulatan, dan status dijual tidak berubah.
- Satu usaha punya dua produk berkode sama: yang masih dijual didahulukan, lalu yang
  terakhir laku; lainnya dihapus seperti tombol Hapus (riwayatnya tetap).
- Tidak disambung: produk pusat yang sedang tidak aktif (nanti hilang dari kasir), dan
  kode yang di satu sisi tagihan tetapi di sisi lain bukan (untungnya beda kolom).
- Produk tanpa kode atau tanpa pasangan dibiarkan, lihat bagian di atas.
- Bisa dibatalkan: nama, kode, dan modal lama tetap tersimpan di barisnya.

**Sebelum migrasi dijalankan** ada perintah yang menampilkan daftar produk yang
harganya akan berubah (harga sekarang → harga baru), juga yang berganti kategori atau
digabung, tanpa mengubah apa pun.

### Letak kode

- `Services.CentralCatalog` melayani kedua sumber; `fill` menentukan modal dari
  sumber organisasinya. `Services.list_products/1` menggabungkan produk tersambung
  dan produk lama.
- Harga tagihan mengikuti sumber pada pengecekannya (`inquiry.source`), bukan hanya
  ada tidaknya produk pusat: tanpa ini, tagihan usaha berakun sendiri akan kena
  untung pengelola.
- `note_vendor_price` membandingkan biaya SBI dengan modal di pusat.
- `ServiceProductLive.Index` dan `/admin/services/new`, `/:id/edit` dihapus;
  `/admin/services/central` diarahkan ke `/admin/services`.

## Yang perlu Anda ketahui

- **Harga SBI pengelola terlihat oleh usaha berakun sendiri** sebagai "Modal".
  Mereka memang sudah bisa melihat harga SBI dari akunnya sendiri. Usaha di layanan
  pusat tetap hanya melihat harga usaha.
- **Modal hanya sebaru Perbarui harga** yang ditekan pengelola di Layanan pusat.
- **Mematikan produk di pusat menghentikan penjualannya di semua usaha.**
- **Usaha berakun manual** (kasir membeli lewat aplikasi penyedia lain) juga memakai
  daftar ini, padahal modalnya bisa berbeda.

## Keadaan yang harus diuji

- Harga jual, modal, dan komisi sebelum dan sesudah tersambung, untuk pulsa, paket
  data, token PLN, dan tagihan 1 dan 3 bulan, di kedua sumber.
- Tagihan yang dicek sebelum pemindahan dan dibayar sesudahnya.
- Modal pusat berubah saat layar kasir terbuka: ditolak seperti sekarang, dengan
  pesan harga berubah.
- Produk pusat dimatikan, dihidupkan, gangguan, dan diganti kodenya.
- Dua produk berkode sama; kode dengan huruf besar-kecil atau spasi berbeda; produk
  yang sudah dihapus; organisasi lain dengan kode yang sama.
- Pindah ke layanan pusat dan kembali: untung tetap, modalnya berganti.
- Kasir dan admin organisasi lain tidak bisa mengubah apa pun.

## Peluncuran

1. Pengelola menekan Perbarui harga, supaya modal pusat terbaru.
2. Perintah daftar perubahan harga dijalankan dan diperiksa pemilik.
3. Migrasi, lalu restart.

## Tambahan setelah pemeriksaan (27 Desember 2026)

- **Usaha tanpa akun deposit yang aktif** (dan tidak di layanan pusat) tidak melihat
  daftar produk pusat, di halaman maupun di Excel: ia belum pernah melihat harga
  SBI dari akunnya sendiri, dan kelak bisa menghitung untung pengelola dari harga
  usahanya. Halamannya menulis bahwa akun depositnya belum ada.
- **Biaya tagihan yang berbeda** antara API dan catat manual (dari isian lama):
  popup menyebut keduanya dan mengosongkan kolomnya, supaya menyimpan perubahan
  lain tidak diam-diam menghapus biaya manualnya.
- **Daftar perubahan sebelum upgrade** menyebut harga yang menggantikan produk
  berkode ganda, atau bahwa penggantinya sedang tidak dijual.
