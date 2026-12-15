# Pesan dari meja (QR) untuk kedai kopi

Tanggal: 2026-12-16 · Branch: `feat/pesan-meja` (dari `master`)

## Maksud

Di kedai kopi, pelanggan duduk dulu lalu antre ke kasir untuk memesan. Dengan
QR di tiap meja, pelanggan memesan dari HP-nya sendiri; pesanan masuk ke kasir
lengkap dengan nomor meja dan nama, pelanggan membayar di kasir, pelayan
mengantar ke meja itu. Kasir tidak lagi mencatat pesanan sambil antre dan tidak
salah dengar; pelayan tahu harus ke meja mana.

Bukan bagian (ditunda): bayar online / payment gateway, status pesanan di HP
pelanggan, varian dan catatan per item (tahap 2 kedai kopi), layar barista
(tahap 3), split bill, service charge, laporan per meja, toko ritel.

## Pendekatan

- **Tabel pesanan meja tersendiri** ← dipilih. Pesanan dari publik disimpan
  terpisah sampai kasir mengambilnya; saat dibayar, ia menjadi penjualan biasa
  lewat `Sales.create_sale/3`. Penjualan, Tunda, stok dan aturan shift tidak
  dilonggarkan.
- Memakai ulang Tunda (`held_carts`): lebih sedikit tabel, tapi Tunda wajib
  punya kasir dan shift, dan pesanan iseng dari luar bercampur dengan daftar
  Tunda kasir.
- Pesanan langsung menjadi penjualan "menunggu": menyentuh aturan inti
  penjualan (shift, stok, laporan). Terlalu berisiko.

## Yang diputuskan pemilik produk

1. Pelanggan **bayar dulu** di kasir, sebelum dibuatkan. Bayar online ditunda;
   di kasir berlaku metode yang aktif seperti biasa.
2. Setiap pesanan **wajib diambil kasir**; kasir bisa menolaknya.
3. Meja **selalu terbuka**: QR meja yang aktif selalu bisa dipakai memesan
   selama kedai buka.
4. Satu meja boleh memesan berkali-kali; **setiap pesanan tagihan sendiri**.
5. Yang bisa dipesan **hanya produk Menu** (`kind: "menu"`) yang aktif.
6. Pelanggan **wajib mengisi nama**.
7. **Hanya cabang kedai kopi** (`Stores.business_type/1 == "coffee"`).
8. Pelayan mengantar; **tidak ada status pesanan** di HP pelanggan.
9. Pesanan yang belum dibayar **batal saat kasir tutup**.
10. **Jumlah meja diatur per kedai** oleh admin organisasi.

## Rancangan

### Meja

- `stores.table_count` (bilangan bulat, bawaan 0, 0-200): jumlah meja kedai
  itu. Diatur admin di `/admin/stores` (form ubah cabang), hanya tampil dan
  hanya bisa diisi lebih dari 0 untuk cabang yang jenis efektifnya kedai kopi.
- Tabel `dining_tables` (per cabang, tanpa `organization_id`, seperti tabel
  per-cabang lain): `store_id`, `number` (1..N), `token`, `active`, timestamps.
  Unik `[store_id, number]` dan unik `token`.
- `Tables.set_count(admin, store, n)` (admin, peran dari database) menyimpan
  `table_count` dan menyelaraskan meja dalam satu transaksi: nomor 1..N yang
  belum ada dibuat, yang nonaktif diaktifkan lagi (token lama tetap berlaku,
  jadi QR yang sudah dicetak tetap bisa dipakai); nomor di atas N dinonaktifkan,
  tidak dihapus.
- **Token**: acak, aman (`:crypto.strong_rand_bytes`), Base64 URL-safe, 22
  karakter. URL meja `/m/<token>`, bukan nomor meja, supaya orang tidak bisa
  mengganti angka untuk memesan atas nama meja lain.
- Halaman admin `/admin/stores/:id/tables`: daftar meja aktif dengan QR
  masing-masing, tombol **Ganti QR** per meja (token baru, QR lama langsung
  mati) dan **Cetak** (halaman siap cetak, beberapa QR per lembar, tiap QR
  diberi label nama kedai dan "Meja N").

### Halaman pesan pelanggan (publik, tanpa login)

- Rute `/m/:token`, `live_session` publik tersendiri, layout ringkas untuk HP.
  Token → meja aktif → cabang aktif bertipe kedai kopi; selain itu halaman
  "QR ini tidak berlaku". Organisasi diturunkan dari cabang lewat
  `Scope.for_store/1`; tidak ada id cabang atau meja dari pelanggan.
- Kalau cabang tidak punya shift terbuka: "Kedai sedang tutup", tanpa tombol
  pesan.
- Menampilkan produk Menu aktif cabang itu: foto, nama, kategori, harga setelah
  promo hari ini (`Promotions.active_for/2` + `apply/2`, hanya tampilan).
- Pelanggan mengisi **Nama** (wajib, 1-40 karakter setelah dipangkas), memilih
  jumlah per item (1-20), lalu **Kirim pesanan**. Sesudahnya: "Pesanan
  terkirim. Silakan bayar di kasir: sebut nama <Nama>, meja <N>." Keranjang
  kosong lagi; boleh memesan lagi (tagihan sendiri).

### Pesanan meja

- Tabel `table_orders` (per cabang): `store_id`, `dining_table_id`,
  `table_number` (salinan), `customer_name`, `status` (`new` → `taken` →
  `paid`, atau `rejected` / `cancelled`), `taken_by_id`, `taken_shift_id`,
  `sale_id`, `cancel_reason`, timestamps. `table_order_items`: `product_id`,
  `name` (salinan), `quantity`.
- `TableOrders.place(token, name, lines)` membaca ulang semuanya di server:
  meja, cabang, shift terbuka, produk Menu aktif milik organisasi itu. Harga
  tidak disimpan; harga dihitung saat dibayar.
- **Batas**: paling banyak 20 baris per pesanan; paling banyak 5 pesanan `new`
  per meja; per alamat IP 10 pesanan per 10 menit (ETS seperti
  `ZahlungsWeb.LoginThrottle`, IP dari `ZahlungsWeb.ClientIp`).
- Perubahan disiarkan di `"table_orders:store:<id>"` (`TableOrders.subscribe/1`).

### Di kasir (`/cashier`, cabang kedai kopi)

- Tombol **Pesanan meja** dengan jumlah pesanan `new`, bunyi saat ada yang
  baru (hook beeper yang ada). Membuka sheet berisi pesanan `new` terlama
  dulu: "Meja 5 · Budi · 3 item · 2 menit lalu" beserta itemnya.
- **Ambil**: hanya kalau keranjang kosong (kalau tidak: "Kosongkan atau tunda
  keranjang dulu."). Mengunci pesanan, harus masih `new`, menjadi `taken` oleh
  kasir dan shift itu; itemnya masuk keranjang dengan harga dan promo sekarang;
  produk yang sudah tidak aktif dibuang dengan pemberitahuan. Keranjang membawa
  label "Meja 5 · Budi".
- **Bayar** lewat alur biasa (popup, `confirm_checkout`). `create_sale/3`
  menerima `table_order_id`: di dalam transaksinya pesanan dikunci, harus
  `taken` oleh kasir itu, lalu menjadi `paid` dengan `sale_id`; penjualan
  menyalin `table_number` dan `order_name`.
- **Kembalikan ke antrean**: mengosongkan keranjang meja itu mengembalikan
  pesanan ke `new`.
- **Tolak**: pesanan `new` menjadi `rejected` (iseng, salah meja).
- Struk dan detail penjualan menulis "Meja 5 · Budi".

### Kasir tutup

- `Shifts.close_shift/3`: pesanan `taken` oleh shift yang ditutup kembali ke
  `new`. Kalau sesudah itu cabang tidak punya shift terbuka lagi, semua
  pesanan `new` cabang itu menjadi `cancelled` ("kasir tutup").

## Yang diserahkan ke pembuat

Tata letak halaman pelanggan dan sheet kasir (ikuti MD3), nama modul dan
fungsi selain yang disebut, susunan halaman cetak.

## Pertanyaan terbuka

- **Membuat gambar QR.** Belum ada library QR di proyek. Pilihan: (a) tambah
  dependensi `eqrcode` (Elixir murni, MIT, tanpa kode native), atau (b) tulis
  pembuat QR sendiri (ratusan baris, rawan salah), atau (c) halaman meja hanya
  menampilkan link, QR dibuat pemilik di luar aplikasi.
