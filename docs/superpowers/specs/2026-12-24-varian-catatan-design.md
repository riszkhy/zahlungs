# Varian dan catatan menu (kedai kopi, tahap 2) — desain

Tanggal: 2026-12-24 · Status: selesai · Branch `feat/varian-catatan` (kasir), `feat/varian-qr` (halaman QR)

## Latar belakang

Satu menu hanya punya satu harga dan muncul sekali di keranjang. Es Kopi Susu
ukuran besar harus dibuat sebagai produk terpisah, "gula sedikit" tidak bisa
dicatat, dan barista hanya mendengarnya dari kasir.

## Tujuan

1. Kasir kedai menjual satu menu dengan ukuran, level gula, dan tambahan, dengan
   harga yang benar, tanpa produk ganda.
2. Pilihan dan catatan sampai ke barista lewat struk.
3. Pelanggan yang memesan dari QR meja memilih sendiri.
4. Untung tetap benar bila tambahan punya modal.

Di luar cakupan: tiket dan layar barista (tahap 3), stok bahan dan resep, laporan
per pilihan, pilihan untuk barang berstok, pilihan yang berbeda per toko, paket,
harga tambahan minus.

Yang tidak boleh terjadi:

- Toko ritel melihat perubahan apa pun di kasir, form barang, atau struk.
- Menu tanpa pilihan butuh ketukan lebih banyak daripada sekarang.
- Pelanggan membayar harga yang tidak dilihat kasir di layar.
- Ada jalur kedua untuk mencatat penjualan.

## Pendekatan

- **A. Grup pilihan yang dipakai bersama (dipilih).** "Ukuran" dibuat sekali dan
  dipasang ke banyak menu. Perlu satu halaman pengaturan.
- B. Pilihan ditulis di tiap menu. Paling mudah dipahami, tetapi 30 menu berarti
  30 kali mengetik, juga saat harga berubah.
- C. Tiap ukuran jadi produk terkait. Laporan per ukuran langsung ada, tetapi
  ukuran × gula × tambahan menjadi puluhan produk.

## Istilah dan aturan

**Grup pilihan** milik organisasi: nama (1-40 huruf, unik), jenis, urutan, dan
1-20 pilihan.

- Jenis **Pilih satu**: harus dipilih tepat satu. Satu pilihan boleh ditandai
  bawaan.
- Jenis **Boleh beberapa**: nol atau lebih.

**Pilihan**: nama (1-40 huruf, unik dalam grupnya), harga tambahan dan modal
tambahan (rupiah bulat, 0 sampai 10.000.000; kosong = 0), urutan, dan tanda
tersedia atau habis.

- Grup dipasang ke menu mana pun (paling banyak 10 grup per menu). Barang
  berstok tidak pernah punya pilihan; menu yang diubah menjadi barang melepas
  grupnya.
- Pilihan habis tidak ditawarkan. Grup yang semua pilihannya habis dilewati,
  supaya menunya tetap bisa dijual.
- Pilihan bawaan harus tanpa harga tambahan, supaya tidak ada tambahan harga yang
  masuk tanpa dipilih seseorang.
- Bila pilihan bawaan habis, tidak ada yang dipilihkan: kasir harus memilih.
- "Habis" berlaku untuk semua toko, sama seperti menu aktif/nonaktif sekarang.
- Menghapus grup atau pilihan diperbolehkan. Penjualan lama tidak berubah karena
  menyimpan salinannya.

**Harga satuan** = harga menu + jumlah harga tambahan. **Modal satuan** = modal
menu + jumlah modal tambahan. Promo dihitung dari harga satuan itu dengan aturan
yang ada: persen ikut memotong tambahan, promo rupiah per unit tidak berubah.

**Catatan** per baris: teks bebas sampai 100 huruf, hanya untuk menu.

**Baris** di keranjang ditentukan oleh menu + pilihan + catatan. Menambah yang
sama persis menaikkan jumlahnya; berbeda sedikit saja menjadi baris baru. Batas
999 berlaku per baris.

## Yang dilihat admin

### Pilihan menu (`/products/options`)

Dibuka dari tombol "Pilihan menu" di halaman Produk. Tombolnya hanya ada bila
organisasinya kedai kopi atau punya toko kedai kopi.

```
Pilihan menu                                        [Grup baru]
Ukuran     Pilih satu        Reguler · Besar +5.000        12 menu
Gula       Pilih satu        Normal · Sedikit · Tanpa      15 menu
Tambahan   Boleh beberapa    Extra shot +6.000 · Oat milk (habis)  9 menu
```

- Form grup: nama, jenis, daftar pilihan (nama, harga tambahan, modal tambahan,
  bawaan, habis), naik/turun, tambah dan hapus baris.
- "Dipakai di": daftar menu per kategori dengan centang dan "Pilih semua" per
  kategori, supaya 30 menu tidak dibuka satu per satu.
- Urutan grup di halaman ini adalah urutan yang dilihat kasir dan pelanggan.
- Menghapus grup menanyakan dulu dan menyebut jumlah menunya.
- Tanda habis bisa diubah langsung dari daftar, tanpa membuka form.

### Form menu

Bagian "Pilihan" berisi centang grup yang ada, hanya untuk jenis Menu dan hanya
bila grupnya sudah ada.

Keduanya hanya untuk admin, menurut peran di database.

## Yang dilihat kasir

### Memilih

Mengetuk menu (atau memindai/mengetik SKU-nya) yang punya pilihan membuka popup:

```
Es Kopi Susu                      Rp 18.000
Ukuran     (•) Reguler   ( ) Besar +5.000
Gula       (•) Normal    ( ) Sedikit   ( ) Tanpa
Tambahan   [ ] Extra shot +6.000   [ ] Oat milk +8.000
Catatan    [ es sedikit                    ]
                    [Batal]  [Tambah · Rp 18.000]
```

- Pilihan bawaan sudah terpilih, jadi pesanan biasa cukup ketuk Tambah.
- Tambah mati selama ada grup "Pilih satu" yang belum dipilih, dan namanya
  disebut.
- Harga di tombol mengikuti pilihan, setelah promo.
- Menu tanpa pilihan tetap langsung masuk keranjang.

### Keranjang

```
Es Kopi Susu                         − 1 +      Rp 29.000
Besar, Sedikit, Extra shot
Catatan: es sedikit                    [Ubah]
```

- "Ubah" membuka popup yang sama dengan isinya, untuk semua menu, jadi catatan
  bisa ditulis juga pada menu tanpa pilihan. Bila hasilnya sama dengan baris
  lain, keduanya digabung.
- Bila jumlah barisnya lebih dari satu, popup menanyakan "Berlaku untuk: Semua (2)
  / 1 saja". "1 saja" memisahkan satu gelas menjadi baris sendiri. Harga di
  tombol adalah harga untuk jumlah yang diubah.
- Tambah, kurang, dan hapus bekerja per baris.
- Barang berstok tidak punya "Ubah".

### Baris yang perlu dilengkapi

Baris yang grup "Pilih satu"-nya belum terisi ditandai "Pilih Ukuran" dan tombol
Bayar mati sampai dilengkapi. Ini terjadi bila:

- pesanan meja diambil dan isinya belum lengkap (lihat bawah),
- keranjang Tunda dilanjutkan dan pilihannya sudah dihapus atau habis,
- admin mengubah grupnya selagi keranjang terbuka. Ini diperiksa saat Bayar
  ditekan dan saat penjualan ditolak, seperti perubahan harga sekarang; layar
  tidak berubah sendiri di tengah transaksi.

Pilihan yang sudah tidak berlaku dilepas dari baris, dan kasir diberi tahu nama
menu dan pilihannya. Bila grupnya sendiri sudah tidak berlaku (dihapus, dilepas,
atau semua pilihannya habis), barisnya tidak perlu dilengkapi: harganya kembali
tanpa tambahan itu dan tetap bisa dijual. Kasir selalu melihat total barunya
sebelum membayar.

### Membayar

`Sales.create_sale/3` tetap satu-satunya jalan. Ia menerima id pilihan dan
catatan per baris, membaca harga dan modal dari database, dan memeriksa ulang:
pilihan milik grup yang terpasang di menu itu, masih tersedia, dan tiap grup
"Pilih satu" terisi tepat satu. Bila tidak, penjualan ditolak, layar membaca
ulang, dan barisnya ditandai. Harga yang berubah ditangkap oleh pemeriksaan total
yang sudah ada.

Popup konfirmasi, struk cetak, dan detail penjualan menampilkan pilihan dan
catatan di bawah nama menu. Struk mencetak nama pilihannya saja; harga satuannya
sudah termasuk tambahan.

### Tunda

Menyimpan pilihan dan catatan. Saat dilanjutkan, harga dibaca ulang seperti
sekarang, dan pilihan yang tidak berlaku mengikuti aturan di atas. Jumlah di
daftar Tunda ikut menghitung tambahan. Baris yang belum lengkap boleh ditunda.

## Pesan meja (bagian kedua)

- Halaman QR tetap formulir biasa tanpa login dan tanpa JavaScript.
- Menu dengan pilihan ditampilkan tertutup dengan harga "mulai Rp 18.000";
  diketuk untuk membuka pilihan, catatan, dan jumlah. Menu tanpa pilihan
  menampilkan jumlah langsung, catatannya di bagian yang bisa dibuka.
- "Tambah dengan pilihan lain" menambah satu isian untuk menu yang sama, tanpa
  menghilangkan yang sudah diketik. Tombol ini tidak mengirim pesanan dan tidak
  dihitung oleh batas 10 pesanan per 10 menit.
- Batas tetap: 20 per baris, 20 baris per pesanan, 5 pesanan menunggu per meja.
- "Mulai" adalah harga menu ditambah pilihan wajib yang termurah dan tersedia.
- Isian yang punya catatan atau pilihan bukan bawaan tetapi jumlahnya kosong tidak
  dibuang diam-diam: "Isi jumlah untuk Es Kopi Susu, atau 0 bila tidak jadi."
- Server memeriksa pilihan dengan aturan yang sama dengan kasir. Yang kurang
  disebut namanya: "Pilih Ukuran untuk Es Kopi Susu.", dan isian tidak hilang.
- Panel "Pesanan meja" di kasir menampilkan pilihan dan catatan. Mengambil
  pesanan mengisi keranjang lengkap; yang sudah tidak berlaku ditandai.

Sebelum bagian kedua selesai, halaman QR berjalan seperti sekarang. Pesanan dari
menu yang punya pilihan masuk dengan pilihan bawaan bila ada, dan kasir
melengkapi sisanya saat mengambil.

## Laporan

Tidak ada laporan baru. Menu terlaris dan penjualan per kategori tetap per menu,
dengan nilai yang sudah termasuk tambahan. Untung memakai modal satuan yang
sudah termasuk modal tambahan.

## Data

Migrasi baru, bisa dibatalkan, tanpa mengubah data lama. Tabel dan kolom untuk
pesanan meja dibuat di bagian kedua; bagian pertama belum memakainya:

| Tabel | Isi |
|---|---|
| `option_groups` | `organization_id`, nama, jenis, urutan |
| `options` | grup, nama, harga, modal, bawaan, tersedia, urutan |
| `product_option_groups` | menu dan grup, unik |
| `sale_item_options` | baris penjualan, id pilihan (tanpa kunci asing), salinan nama grup, nama, harga, modal |
| `held_cart_item_options` | baris keranjang Tunda, id pilihan (tanpa kunci asing), salinan nama grup dan nama |
| `table_order_item_options` | baris pesanan meja, id pilihan (tanpa kunci asing), salinan nama |

Kolom `note` (100 huruf) di `sale_items`, `held_cart_items`, dan
`table_order_items`. `sale_items.unit_price` dan `purchase_price` sudah termasuk
tambahan, jadi laporan lama tidak perlu diubah.

## Letak kode (untuk pelaksana)

- Konteks baru `Zahlungs.MenuOptions`: grup, pemasangan, dan satu fungsi yang
  memeriksa dan menghitung pilihan satu menu. Fungsi itu dipakai kasir,
  `Sales`, `HeldCarts`, dan `TableOrders`, supaya aturannya tidak bercabang.
- Baris keranjang dan baris `create_sale/3` dikenali per baris, bukan per produk
  seperti sekarang. Barang berstok tetap digabung per produk sebelum stoknya
  dikurangi.
- Popup pilihan dan form grup dibuat sebagai komponen sendiri; `cashier_live.ex`
  sudah 2.300 baris.
- Popup membaca pilihan saat dibuka, tidak dimuat bersama seluruh menu.

## Urutan pengerjaan

1. **Kasir:** data, halaman Pilihan menu, form menu, popup, keranjang,
   penjualan, struk, Tunda, dan pengambilan pesanan meja.
2. **Halaman QR:** pilihan dan catatan oleh pelanggan.

Masing-masing punya rencana sendiri dan bisa di-merge sendiri.

## Pengujian

- Harga dan modal satuan, promo persen dan rupiah, pembulatan, uang kembali.
- Ditolak: pilihan menu lain, grup lepas, habis, dua pada "Pilih satu", kosong
  pada "Pilih satu", pilihan milik organisasi lain, catatan 101 huruf.
- Baris sama digabung, berbeda dipisah; ubah menjadi sama lalu bergabung.
- Barang berstok yang sama di dua baris mengurangi stok sekali dengan benar.
- Tunda dan lanjut: harga berubah, pilihan habis, grup dihapus.
- Pesanan meja: lengkap, kurang, dan pilihan yang habis setelah dipesan.
- Penjualan lama tetap sama setelah grup diubah atau dihapus; retur dan void
  tidak berubah.
- Toko ritel: kasir, form barang, dan struk tidak berubah.

## Keputusan yang diambil saat menulis

- Harga tambahan tidak boleh minus: harga menu adalah ukuran terkecilnya.
- "Habis" berlaku di semua toko dan diubah admin, sama seperti menu nonaktif.
- Struk tidak merinci harga tiap tambahan, supaya tetap pendek di kertas 58 mm.
- Catatan ikut menentukan baris, supaya "tanpa es" tidak berlaku untuk dua gelas.

Ditambahkan setelah pemeriksaan spec:

- Pilihan bawaan harus tanpa harga tambahan.
- "Ubah" pada baris berjumlah lebih dari satu bisa untuk semua atau satu saja.
- Grup yang tidak berlaku lagi melepas pilihannya, tidak mengunci barisnya.
- Perubahan admin diperiksa saat Bayar, tidak disiarkan ke layar kasir.
- Salinan pilihan tidak diikat ke tabel pilihan, supaya penjualan tidak gagal
  karena sebuah pilihan baru saja dihapus.
