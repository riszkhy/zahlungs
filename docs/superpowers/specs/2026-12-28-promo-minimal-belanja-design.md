# Promo minimal belanja (sub-proyek 3 program promo) — desain

Tanggal: 2026-12-28 · Status: disetujui 2026-12-28
Branch: `feat/promo-minimal-belanja`
Dasar: `2026-10-31-promo-produk-design.md`, `2026-12-27-promo-beli-gratis-design.md`

## Tujuan

Admin bisa membuat promo seperti "belanja Rp 100.000, potong Rp 10.000". Begitu
belanjaan mencapai batasnya, nota dipotong sendiri. Kasir diberi tahu kurang
berapa lagi, supaya bisa menawarkan tambahan.

Berhasil bila:

1. Server menghitung sendiri saat nota disimpan, dengan aturan yang sama
   seperti layar kasir.
2. Struk menampilkan potongannya sebagai satu baris, sedangkan omzet per
   produk, omzet per kategori dan laba di laporan sudah dikurangi potongan itu.
3. Uang di laporan cocok: penjualan kotor − promo − diskon + pajak = penjualan
   bersih, di laporan shift maupun rekap harian.

Di luar cakupan: minimal belanja untuk produk atau kategori tertentu, berlaku
kelipatan, batas pemakaian, voucher, hadiah barang, syarat cara bayar atau jam,
promo untuk Layanan (PPOB).

## Cara yang dipertimbangkan

| Cara | Untung | Rugi |
| --- | --- | --- |
| **A. Dicatat per nota, dibagi ke tiap baris** (dipilih 2026-12-28) | Struk mudah dibaca, laba dan omzet per produk benar | Perlu kolom baru di nota dan barisnya |
| B. Dicatat di nota saja | Lebih sederhana | Laba dan omzet per produk terlalu tinggi |
| C. Mengisi kolom Diskon kasir | Paling cepat | Kasir bisa mengubahnya, kena batas diskon kasir, tidak terlihat promo mana |

## Aturan

**Belanja** = jumlah harga barang di nota setelah promo produk (persen, rupiah,
beli X gratis Y), sebelum diskon manual dan pajak. Barang titipan tidak
dihitung dan tidak dipotong.

- **Potongan rupiah**: tepat sebesar nilainya.
- **Potongan persen**: persen dari belanja, dibulatkan ke bawah ke rupiah penuh,
  paling banyak sebesar "maksimal potongan" bila diisi.
- **Satu promo belanja per nota**: yang batasnya tercapai dan potongannya
  terbesar; sama besar → promo yang lebih lama. Tidak berlaku kelipatan. Untuk
  bertingkat, admin membuat beberapa promo.
- **Digabung dengan promo produk** (diputuskan 2026-12-28).
- **Diskon manual** tetap boleh; paling banyak sebesar sisa setelah semua promo,
  dan batas persen kasir dihitung dari sisa itu ("... dari subtotal setelah
  promo.").

Contoh dengan "belanja 100.000 potong 10.000":

| Belanjaan | Potongan | Dibayar |
| --- | --- | --- |
| 99.000 | 0 | 99.000 |
| 100.000 | 10.000 | 90.000 |
| 250.000 | 10.000 | 240.000 |
| 120.000, diskon produk 12.000 | 10.000 (belanja 108.000) | 98.000 |
| 90.000 dan titipan 30.000 | 0 | 120.000 |
| 110.000 dan titipan 30.000 | 10.000 | 130.000 |

Dengan "belanja 100.000 potong 10%, maksimal 20.000": 150.000 dipotong 15.000,
300.000 dipotong 20.000.

**Batas yang diterima.** Karena belanja dihitung setelah promo produk, diskon
produk bisa membuat nota jatuh sedikit di bawah batas. Belanjaan 104.000 dengan
diskon produk 5.000 menjadi 99.000 dan tidak dapat potongan belanja, padahal
tanpa diskon produk pelanggan membayar 94.000. Pengingat di bawah memberi tahu
kasir "kurang Rp 1.000 lagi".

### Pembagian ke baris

Potongan dibagi ke baris yang bukan titipan menurut harganya setelah promo
produk. Bagian tiap baris tidak pernah melebihi harga baris itu, dan jumlahnya
persis sama dengan potongan nota. Bila harga barangnya rupiah penuh, bagiannya
juga rupiah penuh.

Contoh: kopi susu 80.000 dan roti 28.000, potongan 10.000 → 7.407 dan 2.593.

Totalnya tidak bergantung pada urutan barang di keranjang.

### Pengingat untuk kasir

"Belanja Rp 100.000 potong Rp 10.000: kurang Rp 8.000 lagi", di bawah daftar
barang, bersama pengingat beli X gratis Y.

- Muncul bila belanja sudah setengah dari batasnya atau lebih, supaya tidak
  selalu tampil di nota kecil.
- Hanya promo terdekat yang memberi potongan lebih besar daripada yang sudah
  didapat. Dengan tingkat 100.000 dan 200.000, nota 150.000 menampilkan yang
  200.000.
- Bila ada barang titipan di keranjang, ditambah "(barang titipan tidak
  dihitung)".

## Data

Satu migrasi: menambah kolom, dan melebarkan `promotions.kind` dari 10 ke 20 huruf
(nama jenis baru tidak muat). Data lama tidak berubah.

`promotions`:

| Kolom | Isi |
| --- | --- |
| `kind` | nilai baru `spend_amount` dan `spend_percent` |
| `value` | rupiah atau persen, seperti jenis lain |
| `min_spend` | baru, decimal(12,2), nullable: batas belanja |
| `max_discount` | baru, decimal(12,2), nullable: maksimal potongan, hanya `spend_percent` |

Kedua jenis ini tidak punya produk atau kategori (`promotion_targets` kosong).
Jenis lain menyimpan kedua kolom baru kosong.

`sales`:

| Kolom | Isi |
| --- | --- |
| `spend_discount` | baru, decimal(12,2), bawaan 0: potongan belanja nota ini |
| `promotion_id` | baru, nullable, dikosongkan bila promonya dihapus |
| `promotion_name` | baru, salinan nama promo saat transaksi |

`sale_items`:

| Kolom | Isi |
| --- | --- |
| `spend_discount` | baru, decimal(12,2), bawaan 0: bagian baris ini |

Yang tetap berlaku:

- `line_total` = `unit_price × quantity − discount − spend_discount`;
- `sales.subtotal` = jumlah `line_total`, jadi setelah semua promo;
- `total` = `subtotal − discount + tax`;
- `sales.spend_discount` = jumlah `spend_discount` barisnya.

Karena itu laporan yang membaca `line_total` benar tanpa diubah. Yang
menampilkan nota menambahkan kembali `spend_discount` ke baris dan subtotal.

Nota lama bernilai 0 dan tidak berubah. Versi lama aplikasi tetap jalan setelah
migrasi: promo jenis baru tidak punya produk atau kategori, jadi dilewati.
`down` mengubah promo jenis baru menjadi nonaktif berjenis `amount` sebelum
menghapus kolomnya; total nota tetap, tetapi rincian potongannya hilang.

## Perubahan di `Zahlungs.Promotions`

- `apply/2` tidak berubah: promo per baris, dan mengabaikan jenis baru. Harga
  satu barang (popup pilihan menu, menu QR) tetap tanpa potongan belanja.
- Baru, murni, di `Promotions.Rule` atau modul di sampingnya: dari baris hasil
  `apply/2` dan daftar promo, menghasilkan promo belanja yang kena, potongannya
  dan bagian tiap baris. Layar kasir dan `Sales.create_sale/3` memakai fungsi
  yang sama.
- Pengingat belanja, murni juga.
- `offers/2` (label per menu di halaman QR) tidak ikut; ada teks baru per promo:
  "Belanja Rp 100.000 potong Rp 10.000", "Belanja Rp 100.000 potong 10% (maks.
  Rp 20.000)".
- `report/3` menambah promo belanja dari notanya: potongan, dan jumlah serta
  omzet barang bukan titipan di nota itu.

`Sales.create_sale/3` menghitungnya di dalam transaksi, setelah promo produk.
Total yang berbeda dari layar ditolak seperti sekarang.

## Layar

- **Admin, Promo:** dua jenis baru, "Minimal belanja, potong Rp" dan "Minimal
  belanja, potong %". Bila dipilih, muncul isian "Minimal belanja" dan, untuk
  persen, "Maksimal potongan (boleh kosong)"; pilihan produk dan kategori
  disembunyikan. Yang sudah diketik atau dipilih tidak hilang saat jenis
  diganti. Daftar menampilkan teks promonya, dan "Semua barang" sebagai
  sasarannya.
- **Kasir dan popup bayar:** "Subtotal" sebelum potongan belanja, lalu satu
  baris dengan nama promo dan potongannya, lalu Diskon, Pajak, Total. "Hemat
  promo" tetap hanya promo produk.
- **Struk dan detail penjualan:** susunan yang sama. Harga tiap baris belum
  dikurangi potongan belanja.
- **Halaman QR meja:** teks promonya satu kali di atas menu.
- **Laporan penjualan:** "Potongan promo" mencakup keduanya; tabel "Per promo"
  memuat promo belanja, tanpa kolom baru.
- **Laporan shift dan rekap harian:** angka "Promo" dan "Penjualan kotor"
  mencakup keduanya.

Tidak berubah: Tunda (daftarnya menampilkan total tanpa promo), pesanan meja,
keranjang setelah koneksi putus, piutang, stok, retur dan void (seluruh nota),
laporan titipan.

## Isian yang ditolak

- "Minimal belanja" kosong, 0, negatif, atau di atas 1.000.000.000.
- Potongan rupiah 0 atau sama besar atau lebih besar dari minimal belanja (itu
  juga menangkap isian yang tertukar).
- Persen di luar 0 sampai 100; "maksimal potongan" 0 atau negatif.
- Rupiah dengan sen, di isian promo jenis ini.
- Angka yang ditulis meragukan, seperti "100,000.00", ditolak seperti isian
  Nilai sekarang.
- Mengganti jenis ke promo produk tanpa memilih produk atau kategori.

## Tes

- Aturan: kedua tabel contoh di atas; persen dibulatkan ke bawah dan dibatasi;
  dua tingkat; seri; digabung dengan persen dan beli-gratis; semua barang
  titipan; keranjang kosong.
- Sifat umum dengan keranjang acak (benih tetap): jumlah bagian sama dengan
  potongan; tidak ada bagian di atas harga barisnya atau di barang titipan;
  total tidak bergantung urutan baris.
- Pengingat: di bawah setengah, tepat setengah, sudah tercapai, tingkat
  berikutnya, tingkat berikutnya yang tidak lebih besar, ada titipan.
- Validasi di atas; ganti jenis mengosongkan kolom yang tidak dipakai.
- `create_sale/3`: kolom nota dan baris, total cocok dengan layar, batas diskon
  kasir dihitung dari sisa setelah promo, nota piutang.
- Laporan: omzet per produk, laba, "Potongan promo", "Per promo", laporan shift
  dan rekap harian cocok uangnya; laporan titipan tidak berubah.
- Struk, detail penjualan, layar kasir, popup bayar, form admin, halaman QR.
- Migrasi naik dan turun di database tes.

## Pemasangan

Database yang dipakai di sini adalah database production. Migrasinya hanya
dijalankan setelah pemilik menyetujuinya khusus untuk production. Promo jenis
baru baru boleh dibuat setelah server production memakai versi baru, karena
versi lama tidak memotongnya.
