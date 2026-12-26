# Mode kedai kopi, tahap 1: jenis usaha, produk Menu, kasir grid menu

Tanggal: 2026-12-09 · Branch: `feat/fnb-kedai-kopi` (dari `master`)

## Maksud

Zahlungs akan ditawarkan ke pemilik **kedai kopi** lain, di samping toko ritel
yang sudah memakainya. Kedai kopi di sini: pelanggan memesan dan **membayar
dulu di kasir**, lalu barista membuatnya; tidak ada meja, tidak ada open bill.

Kendala utamanya ada di kode sekarang: `Sales.create_sale/3` menolak penjualan
yang stoknya kurang, dan menu racikan ("Es Kopi Susu") tidak punya stok unit,
jadi tidak bisa dijual. Kasir juga dibuat untuk scan barcode, bukan memilih
menu bergambar.

Tahap 1 membuat kedai kopi **sudah bisa berjualan**. Tahap berikutnya punya
desain sendiri: (2) varian dan catatan (ukuran, level gula, tambahan shot),
(3) tiket atau layar barista. Bahan baku/resep mungkin menyusul setelahnya.

Ukuran berhasil:

- Pemilik baru memilih "Kedai kopi" saat daftar; kasirnya langsung menampilkan
  menu bergambar dan menjual menu tanpa stok.
- Satu pemilik bisa punya cabang toko dan cabang kedai dalam satu organisasi.
- Pemilik dan cabang yang sudah ada **tidak merasakan perubahan apa pun**.
- Aturan uang, shift, laci, promo, piutang, Tunda, retur dan void tetap satu
  jalur (`Sales`, `HeldCarts`), dengan pengecualian stok untuk Menu.
- Tidak ada dependensi baru.

## Tujuan, bukan tujuan, anti-tujuan

Tujuan:

1. Jenis usaha (`retail` = Toko, `coffee` = Kedai kopi) dengan bawaan per
   organisasi dan pilihan per cabang.
2. Jenis produk **Barang** (berstok, seperti sekarang) atau **Menu** (tanpa
   stok unit).
3. Kasir di cabang kedai: grid menu bergambar dengan chip kategori; Barang
   tetap bisa dijual di sana.

Bukan tujuan (tahap ini): varian/modifier, catatan per item, tiket atau layar
barista, resep dan stok bahan, meja/open bill, service charge, jenis pesanan
(dine-in/take-away/ojol), laporan khusus FnB, struk dengan tata letak beda,
jenis usaha lain selain dua ini.

Anti-tujuan (gagal walau "jalan"):

- Toko yang sudah ada melihat perubahan di kasir, form produk atau laporannya.
- Ada jalur kedua untuk mencatat penjualan (misalnya `create_sale` khusus FnB).
- Menu dapat dijual di cabang toko, atau stok Barang terlewati di cabang kedai.
- Retur/void sebuah Menu menambah baris `product_stocks`.

## Pendekatan

Dibandingkan:

- **A. Per organisasi saja.** Paling sederhana, tapi pemilik dengan minimarket
  dan kedai tidak terlayani, dan satu email hanya bisa ada di satu organisasi.
- **B. Per cabang dengan bawaan organisasi, katalog tetap bersama, produk
  diberi jenis Barang/Menu.** ← **dipilih** (oleh pemilik produk). Mengikuti
  struktur yang ada: cabang sudah menentukan stok, zona waktu dan akun
  deposit; kasir sudah membaca cabang dari shift yang buka (`@sale_scope`).
- **C. Per cabang dengan katalog terpisah per cabang.** Membongkar prinsip
  katalog bersama yang menjadi dasar laporan, promo dan stok; biaya terlalu
  besar.

## Yang diputuskan

### 1. Jenis usaha

- `organizations.business_type`: `"retail"` | `"coffee"`, tidak null, bawaan
  `"retail"`. Migrasi mengisi semua organisasi yang ada dengan `"retail"`.
- `stores.business_type`: `"retail"` | `"coffee"` | `NULL`. `NULL` = ikut
  organisasi. Migrasi membiarkan semua cabang yang ada `NULL`.
- Jenis usaha efektif sebuah cabang: `Stores.business_type(store)` =
  `store.business_type || organisasi.business_type`. Semua tempat yang
  bertanya "cabang ini kedai atau toko?" memakai fungsi ini.
- Nilai disimpan dalam bahasa Inggris (`retail`, `coffee`); teks layar
  "Toko" / "Kedai kopi".

Di mana diatur:

- **Daftar** (`/signup`, `SignupController`, `Organizations.register/1`):
  pilihan "Jenis usaha" berupa dua kartu (Toko / Kedai kopi), wajib, bawaan
  Toko. Disimpan di organisasi; cabang pertama dibuat dengan `NULL` (ikut).
- **Cabang** (`/admin/stores`, admin): field "Jenis usaha" berupa select:
  "Ikut organisasi (<jenis efektif organisasi>)", "Toko", "Kedai kopi".
  Bawaan organisasi juga diubah di halaman ini (admin).
- **Kunci:** jenis efektif cabang tidak boleh berubah selama cabang itu punya
  shift yang masih buka. Mengubah `stores.business_type` di cabang dengan
  shift buka → error pada field. Mengubah bawaan organisasi ditolak kalau ada
  shift buka di cabang mana pun yang `NULL` (ikut). Dicek di context (di dalam
  transaksi, baca ulang dari database), bukan hanya di layar.

### 2. Jenis produk

- `products.kind`: `"goods"` | `"menu"`, tidak null, bawaan `"goods"`.
  Migrasi mengisi semua produk yang ada `"goods"`.
- Teks layar: "Barang (punya stok)" / "Menu (tanpa stok)", segmented/chip di
  form produk (lihat mockup §5).
- Menu **tidak punya**: stok (`product_stocks` tidak dibaca dan tidak ditulis),
  barcode (dikosongkan), konsinyasi (`consignment` false, supplier titip
  tidak berlaku). Changeset menolak/membersihkan kombinasi itu; form
  menyembunyikan field-nya.
- Menu **punya**: nama, SKU (tetap dibuat seperti sekarang), kategori, harga
  jual, harga beli = **modal per porsi** (taksiran manual, dipakai laporan
  laba seperti sekarang), margin, foto (`image_url`), aktif/nonaktif.
- Jenis produk bisa diubah setelah dibuat. Barang → Menu: stok yang ada
  dibiarkan di `product_stocks` (tidak dihapus) tapi tidak dibaca lagi.
  Menu → Barang: stok mulai dari 0 di tiap cabang.
- Produk virtual `stock` untuk Menu selalu dianggap "tersedia": Catalog
  mengembalikan Menu tanpa syarat stok (`in_stock: true` tidak membuang Menu).
  Layar menampilkan Menu tanpa angka stok.

### 3. Penjualan, Tunda, retur, void

Satu jalur tetap `Sales.create_sale/3`:

- Item Menu **tidak** melewati `decrement_stock`; item Barang tetap memakai
  `UPDATE ... WHERE stock >= qty` seperti sekarang.
- **Di cabang toko, Menu ditolak**: `create_sale/3` mengembalikan
  `{:error, {:not_sold_here, nama_produk}}` bila ada item Menu dan jenis
  efektif cabang shift adalah `retail`. Jenis efektif dibaca di dalam
  transaksi, dari cabang shift yang dikunci (bukan dari layar).
- `sale_items` mendapat salinan `stocked :boolean` (tidak null, bawaan `true`;
  migrasi mengisi baris lama `true`): `true` untuk Barang, `false` untuk Menu,
  disalin saat penjualan seperti harga. `return_sale` dan `void_sale` hanya
  mengembalikan stok item yang `stocked`. (Jenis produk bisa berubah setelah
  dijual; salinan ini yang dipercaya.)
- Promo, diskon dengan batas kasir, pajak, piutang, metode bayar: tidak
  berubah. Menu boleh jadi target promo (bukan konsinyasi).
- **Tunda** (`HeldCarts.resume/2,3`): Menu aktif selalu kembali utuh (tidak
  dipotong stok); Barang tetap seperti sekarang. Menu di cabang toko (bisa
  terjadi bila cabang diubah jenisnya) dibuang dan dihitung `adjusted`.

### 4. Kasir

Jenis efektif cabang **shift yang buka** (`@sale_scope`, bukan pilihan navbar)
menentukan tampilan `/cashier`:

- **Toko** (`retail`): sama persis dengan sekarang. Daftar dan scan hanya
  Barang; scan kode yang ternyata Menu ditolak dengan pesan "Produk ini hanya
  dijual di kedai."
- **Kedai kopi** (`coffee`):
  - Grid tile bergambar (`image_url`; tanpa foto → ikon bawaan) dengan nama
    dan harga; chip kategori di atas ("Semua" + kategori yang punya produk).
  - Menu dan Barang tampil bersama. Barang menampilkan "stok N"; Barang
    dengan stok 0 tetap tampil sebagai **"Habis"** dan tidak bisa ditekan.
  - Tombol/input scan barcode dan kamera **disembunyikan**; pencarian nama
    tetap ada.
  - Keranjang, Bayar (popup konfirmasi), Tunda, Kosongkan, diskon, metode
    bayar, struk: sama dengan mode toko.
  - Jumlah item Menu di keranjang tidak dibatasi stok (dibatasi oleh aturan
    jumlah yang sudah ada, kalau ada); Barang tetap dibatasi stok.
- Tanpa shift buka, kasir tetap seperti sekarang (minta buka shift).
- Gaya MD3 (`MdComponents`, token `--md-*`), seperti revamp kasir
  `2026-11-13-kasir-md3-design.md`.

### 5. Mockup yang disetujui

Empat layar (ditunjukkan dan disetujui 2026-12-09):

1. Daftar: dua kartu "Toko — Barang berstok, scan barcode" dan "Kedai kopi —
   Menu racikan, bayar di kasir"; catatan "Berlaku untuk semua cabang. Bisa
   diubah per cabang nanti."
2. Cabang: "Nama cabang" + select "Jenis usaha" (Ikut organisasi (…) / Toko /
   Kedai kopi); catatan "Tidak bisa diubah selama ada shift yang masih buka di
   cabang ini."
3. Form produk: "Jenis produk" Barang (punya stok) / Menu (tanpa stok); untuk
   Menu catatan "Menu tidak punya stok, barcode, atau titip jual. Foto
   disarankan untuk tampil di kasir."
4. Kasir kedai: chip Semua / Kopi / Non-kopi / Makanan / Botol, grid 3 kolom
   (di layar lebar), Barang "stok 24" dan "Habis", keranjang kanan dengan
   Total, Bayar, Tunda, Kosongkan.

### 6. Halaman lain yang menyentuh stok

- **Laporan stok** (`/reports/stock`, `Catalog.stock_report/2`), stok menipis
  (`list_low_stock_products`, juga di Home) dan **laporan konsinyasi**: hanya
  Barang. Menu tidak muncul sebagai "stok habis".
- **Katalog** (`/catalog`, baca saja): Menu tampil tanpa angka stok; filter
  "ada stok" tidak membuang Menu.
- **Daftar produk admin** (`/admin/products`): kolom/label jenis (Barang /
  Menu) dan filter jenis.
- Laporan penjualan, laba, promo, piutang: tidak berubah (membaca salinan di
  `sale_items`).

### 7. Keputusan tambahan (usulan penulis, setelah pemeriksaan pembangun)

Belum dikonfirmasi pemilik produk secara khusus; dicek saat membaca dokumen.

1. **Bawaan jenis di form produk** mengikuti jenis bawaan organisasi:
   organisasi kedai → Menu, organisasi toko → Barang. Pilihan tetap bisa
   diubah; Menu boleh dibuat di organisasi mana pun (hanya tidak bisa dijual
   di cabang toko).
2. **Mekanisme penyaringan:** stok, stok menipis, Home, laporan stok dan
   konsinyasi menyaring `kind == "goods"` di SQL. Di daftar produk admin
   (cabang mana pun atau "semua cabang") kolom stok untuk Menu berisi "—".
3. **Wizard tambah cabang** (`/admin/stores/register`, `StoreLive.FormFields`)
   ikut menampilkan select "Jenis usaha" (bawaan "Ikut organisasi"). Cabang
   baru belum punya shift, jadi kunci tidak berlaku di sana.
4. **Bawaan organisasi** diubah lewat kartu kecil di atas daftar
   `/admin/stores`: "Jenis usaha bawaan: Toko / Kedai kopi" + Simpan. Context:
   `Organizations.set_business_type(user, type)`, admin saja (peran dibaca
   dari database), menolak `:open_shift` bila ada shift buka di cabang yang
   ikut organisasi.
5. **Batas jumlah Menu:** sekarang jumlah di keranjang dibatasi stok
   (`update_qty`: `min(item.stock)`), dan `create_sale` tidak punya batas.
   Untuk Menu dipakai batas **999 per baris**, di layar dan di
   `create_sale/3` (ditolak `{:error, :quantity_too_large}`); Barang tetap
   dibatasi stok.
6. **Tunda dengan jenis yang berubah:** saat dilanjutkan, jenis produk
   **sekarang** yang berlaku. Barang yang kini Menu kembali dengan jumlah
   penuh (maks. 999); Menu yang kini Barang dipotong ke stok seperti Barang.
7. **Scanner USB di kedai:** kolom scan disembunyikan, tapi kode yang diketik
   atau di-scan ke kolom pencarian lalu Enter tetap mencari SKU/barcode yang
   persis sama dan menambahkannya (seperti scan sekarang), supaya Barang
   botol berbarcode tetap cepat dijual.

## Batasan

- Lapisan context: LiveView/controller hanya memanggil context. Pengecekan
  jenis cabang, jenis produk dan kunci shift ada di context.
- Multi-tenant: `organizations.business_type` dibaca lewat organisasi
  cabang; `products` sudah terfilter organisasi oleh `Repo`.
- "Jenis efektif" selalu dari cabang shift (penjualan) atau cabang yang
  diedit, tidak pernah dari params.
- Migrasi bisa dibalik.
- Tes memakai `LiveDriver` (belum ada `lazy_html`), fixture yang ada, dan
  menambah fixture/opsi untuk Menu dan cabang kedai. Tes tidak bergantung pada
  urutan atribut HTML.
- Teks layar bahasa Indonesia; kode, komentar dan commit bahasa Inggris.
- Dev DB berisi data nyata: data contoh di kode, tes dan dokumen dibuat-buat.

## Diserahkan ke pembangun

- Nama fungsi dan modul baru di luar yang disebut di atas, dan apakah
  pengecekan "Menu di cabang toko" memakai helper bersama untuk `create_sale`
  dan `HeldCarts`.
- Bentuk persis tile, jumlah kolom grid per lebar layar, ikon bawaan tanpa
  foto, dan urutan tile (usul: urutan kategori, lalu nama).
- Pesan error lain (tetap bahasa Indonesia, pendek).
- Apakah jenis usaha organisasi ditampilkan di halaman operator platform
  (`/platform/organizations`) — boleh, tidak wajib.
- Nama cabang pertama saat daftar sebagai kedai (sekarang "Toko Utama"; boleh
  "Kedai Utama" untuk kedai).
- Seed dev: boleh menambah contoh Menu dengan nama buatan.
