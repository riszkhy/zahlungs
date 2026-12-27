# Promo beli X gratis Y (sub-proyek 2 program promo) — desain

Tanggal: 2026-12-27 · Status: menunggu tinjauan
Branch: `feat/promo-beli-gratis` (dari `master`)
Dasar: `2026-10-31-promo-produk-design.md` (sub-proyek 1)

## Tujuan

Admin bisa membuat promo seperti "beli 2 gratis 1" untuk produk atau kategori.
Kasir cukup memasukkan semua barangnya; yang gratis dipotong sendiri, dan
kasir diberi tahu bila pelanggan tinggal menambah barang untuk mendapat gratis.

Berhasil bila:

1. Barang dari kelompok yang sama dihitung bersama, walau ada di beberapa baris
   (kopi susu biasa dan kopi susu less sugar).
2. Server menghitung sendiri saat nota disimpan, dengan aturan yang sama
   seperti layar kasir.
3. Menambah barang tidak pernah membuat total naik lebih dari harga barang itu,
   selama hanya satu promo yang berlaku untuk barang-barangnya.
4. Pelanggan tidak pernah membayar lebih mahal daripada bila hanya potongan
   persen atau rupiah yang berlaku.

Di luar cakupan: barang gratis dari daftar lain (beli kopi gratis donat), barang
kedua diskon 50%, harga paket, batas per nota, minimum belanja, voucher, promo
untuk Layanan (PPOB).

## Cara yang dipertimbangkan

| Cara | Untung | Rugi |
| --- | --- | --- |
| **A. Gratis dari kelompok yang sama** (dipilih 2026-12-27) | Satu daftar barang, mudah dijelaskan, form hampir sama | Tidak bisa "beli kopi gratis donat" |
| B. Barang gratis dari daftar lain | Lebih luwes | Dua daftar; rumit bila satu produk ada di keduanya |

Cara B bisa menyusul tanpa membongkar A.

## Aturan

"Beli X gratis Y" untuk satu kelompok = semua barang di keranjang yang cocok
dengan produk atau kategori promo itu. Barang titipan tidak ikut dihitung dan
tidak pernah gratis.

### Mana yang gratis

Barang diurutkan dari yang termahal, lalu dibagi per kelipatan X+Y. Di setiap
kelipatan yang penuh, Y barang termurah gratis. Sisa yang tidak genap dibayar
biasa. Harga barang menu termasuk tambahannya (extra shot ikut gratis).

| Keranjang (beli 2 gratis 1) | Potongan |
| --- | --- |
| 2 × 20.000 | 0 |
| 3 × 20.000 | 20.000 |
| 25.000, 20.000, 5.000 | 5.000 |
| 3 × 20.000 dan 1 × 5.000 | 20.000 (yang 5.000 dibayar) |
| 3 × 20.000 dan 3 × 5.000 | 25.000 (satu dari tiap kelipatan) |

Kenapa per kelipatan, bukan "dua yang termurah dari enam": pada baris terakhir
cara itu hanya memotong 10.000, lebih kecil daripada membeli 3 kopi saja, dan
pelanggan akan minta notanya dipecah.

Produk dan harga sama di beberapa baris: yang gratis dicatat di baris dengan
jumlah paling sedikit.

### Kalau ada promo lain

- Satu baris hanya kena satu promo.
- Baris yang punya potongan sendiri (persen atau rupiah) hanya ikut "beli X
  gratis Y" bila total potongannya jadi lebih besar. Kalau sama besar, potongan
  sendiri yang dipakai.
- Baris yang tidak masuk kelipatan penuh tetap memakai potongannya sendiri.
- Dua promo "beli X gratis Y" untuk barang yang sama: yang potongannya lebih
  besar dulu (sama besar: promo yang lebih lama), sisanya untuk yang lain.

Contoh: kopi susu 20.000 diskon 10%, dan kategori Minuman beli 2 gratis 1.
Dua kopi: 10% dipakai, potongan 4.000. Tiga kopi: gratis 1 dipakai, 20.000
(bukan 6.000, dan bukan keduanya). Empat kopi dalam satu baris: 20.000; kopi
keempat tidak dapat 10% karena satu baris satu promo.

Hasilnya tidak bergantung pada urutan barang di keranjang, supaya layar dan
server selalu sama, dan potongannya tidak pernah lebih kecil daripada bila hanya
potongan per baris yang berlaku.

Batas yang diterima: bila beberapa promo bertumpuk di keranjang yang sama,
pilihannya belum tentu yang paling besar, dan menambah barang kadang menaikkan
total lebih dari harganya. Pada prototipe dengan 20.000 keranjang acak
per skenario, hal itu terjadi pada kurang dari 0,5% keranjang yang promonya
sengaja ditumpuk, dan tidak pernah terjadi pada keranjang dengan satu promo.

### Pengingat untuk kasir

Bila sisa barang di luar kelipatan penuh sudah mencapai X, yang kurang tinggal
barang gratisnya. Keranjang menampilkan "Beli 2 gratis 1: tambah 1 Es Teh lagi,
gratis".
Kalimat itu menyebut barangnya, yaitu yang termurah di keranjang yang stoknya
masih cukup, dan hanya muncul bila benar: menambah barang itu tidak menaikkan
total. Menambah barang yang lebih mahal menaikkannya. Bila barang yang sama ada
di keranjang dengan harga berbeda, pilihannya ikut disebut: "Es Kopi Susu
(Reguler)", atau "(tanpa tambahan)".

## Data

`promotions`:

| Kolom | Isi |
| --- | --- |
| `kind` | nilai baru `buy_get`, di samping `percent` dan `amount` |
| `buy_quantity` | baru, integer, nullable: X, 1 sampai 99 |
| `free_quantity` | baru, integer, nullable: Y, 1 sampai X |
| `value` | 0 untuk `buy_get` (kolomnya wajib isi) |

Y tidak boleh lebih besar dari X: itu menangkap isian yang tertukar. Jenis lain
menyimpan kedua kolom itu kosong. Tidak ada tabel baru; `sale_items` tetap.

Satu migrasi, hanya menambah kolom, jadi versi lama tetap jalan sebelum
restart. Versi lama tidak mengenal `buy_get`, maka `down` mengubah promo itu
menjadi nonaktif berjenis `amount` sebelum menghapus kolomnya.

## Perubahan di `Zahlungs.Promotions`

- `apply/2` tetap murni dan tetap satu-satunya aturan, tetapi sekarang melihat
  seluruh keranjang. Bentuk hasilnya sama. Setiap baris yang masuk kelipatan
  membawa `promotion_id` dan `promotion_name`, juga yang dibayar penuh
  (`discount` 0), supaya laporan per promo menghitung barang dan omzet yang
  dibayar, bukan hanya yang gratis.
- `reminders(lines, promotions)`: daftar pengingat untuk kasir, murni; tiap
  pengingat membawa baris yang harus ditambah (`line`).
- `offers(product, promotions)`: teks "Beli 2 gratis 1" untuk satu produk.
- `Sales.create_sale/3` tidak berubah: ia sudah memanggil `apply/2` untuk
  seluruh keranjang di dalam transaksinya dan menolak total yang berbeda dari
  layar.

## Layar

- **Admin, Promo:** pilihan jenis "Beli X gratis Y"; bila dipilih, isian Nilai
  diganti "Beli" dan "Gratis" (bawaan 2 dan 1). Isian lain yang sudah diketik
  tidak hilang saat jenis diganti. Daftar menampilkan "Beli 2 gratis 1".
- **Kasir:** potongan pada baris yang gratis dan "Hemat promo", seperti promo
  sekarang; baris yang dibayar penuh tidak menampilkan nama promo. Pengingat di
  bawah daftar barang. Harga di popup pilihan menu hanya untuk barang di popup
  itu sendiri; yang gratis terlihat setelah masuk keranjang.
- **Struk (layar dan cetak), detail penjualan:** nama promo dan potongan hanya
  pada baris yang potongannya lebih dari 0.
- **Halaman QR meja:** label "Beli 2 gratis 1" di menu yang ikut. Harga menu di
  sana dihitung satu per satu, bukan sebagai satu keranjang.
- **Laporan:** tabel "Per promo" tanpa kolom baru.

Tidak berubah: Tunda, ambil pesanan meja, keranjang setelah koneksi putus
(semuanya menghitung ulang), piutang, batas diskon manual (dari subtotal setelah
promo), stok (barang gratis tetap mengurangi stok), retur dan void (seluruh
nota).

## Tes

- `apply/2`: tabel "Mana yang gratis" di atas; barang tersebar di beberapa
  baris; tambahan menu ikut gratis; barang titipan tidak dihitung; kategori;
  contoh dua, tiga dan empat kopi dengan promo 10%; baris di luar kelipatan
  memakai potongannya sendiri; dua promo beli-gratis.
- Sifat umum dengan keranjang acak (benih tetap): total tidak bergantung urutan
  baris; menambah satu barang tidak menaikkan total lebih dari harganya bila
  hanya ada promo beli-gratis; potongan tidak pernah di bawah potongan per
  baris; potongan tidak melebihi harga baris.
- `reminders/2`: muncul saat kurang 1; tidak muncul saat promo lain lebih
  menguntungkan, saat kelipatan sudah genap, atau tanpa barang yang cocok.
- Validasi: 0, 100, Y > X, kosong; ganti jenis mengosongkan kolom yang tidak
  dipakai.
- `create_sale/3`: potongan tersimpan di baris yang benar, total cocok dengan
  layar, stok berkurang untuk semua barang, laporan per promo.
- Halaman QR: harga menu tidak ikut terpotong, label muncul.
- Layar kasir dan admin lewat LiveDriver; struk tanpa "−Rp 0".
- Migrasi bisa naik dan turun.
