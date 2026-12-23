# Layanan pusat (tahap 2 layanan terpusat) — desain

Tanggal: 2026-12-23 · Status: disetujui 2026-12-23 · Branch `feat/layanan-pusat`

## Latar belakang

Tahap 1 (saldo usaha) dan pengajuan isi saldo sudah selesai. Tahap ini
menyiapkan sisi pengelola: satu akun SBI dan satu daftar produk layanan untuk
semua usaha, lengkap dengan **harga usaha**, yaitu yang nanti dipotong dari
saldo usaha. Keseluruhan program ada di
`2026-12-22-saldo-usaha-design.md`.

## Tujuan

1. Superadmin menyimpan satu akun SBI dan bisa menguji koneksinya.
2. Superadmin menyusun daftar produk dengan modal dan harga usaha.
3. Modal bisa diperbarui dari SBI, dan perubahannya dilihat dulu sebelum
   disimpan.
4. Produk yang sudah disusun sebuah usaha bisa disalin, tidak diketik ulang.

Di luar cakupan: menjual lewat akun pusat, harga jual per usaha, dan memotong
saldo (tahap 3); laporan keuntungan (tahap 4).
**Penjualan layanan, produk, dan akun deposit milik usaha tidak berubah**, dan
usaha belum melihat apa pun dari tahap ini.

## Yang dilihat superadmin

Menu baru **Layanan pusat** (`/platform/services`), berisi akun dan produk:

```
Akun SBI        Data login tersimpan                [Tes koneksi] [Ubah]

Produk (48)     [Produk baru] [Perbarui harga] [Salin dari usaha]
[Cari...]  [Semua kategori v]
Pulsa Contoh 10.000   Modal 10.150    Harga usaha 10.400   Untung 250    Aktif
Token Contoh 20.000   Modal 20.100    Harga usaha 20.500   Untung 400    Aktif
Tagihan Contoh        Admin SBI 2.500/bulan   Biaya pengelola 500/bulan  Aktif
```

Catatan di atasnya: "Belum dipakai untuk penjualan. Usaha masih menjual lewat
akun deposit masing-masing."

### Akun SBI (`/platform/services/account`)

- Isian mengikuti yang diminta penyedia: Member ID, PIN, Password. PIN dan
  password tidak pernah ditampilkan lagi; isian kosong berarti tetap memakai
  yang tersimpan.
- **Tes koneksi** menghubungi SBI dan menampilkan saldo SBI, atau pesan
  gagalnya. SBI hanya dihubungi saat tombol ditekan, tidak setiap halaman
  dibuka.
- Tanpa akun, daftar produk tetap bisa disusun dan katalog publik SBI tetap
  bisa dicari; hanya Perbarui harga yang meminta akun diisi dulu.

### Produk

Formulir berisi pencarian daftar harga SBI (mengisi nama, kode, kategori,
operator, dan modal), lalu:

- Semua produk **wajib punya kode SBI**, dan satu kode hanya sekali di daftar.
- Pulsa, paket data, token: modal, untung (rupiah atau persen), pembulatan
  harga (tidak, 100, 500, 1.000). Harga usaha dihitung langsung saat mengisi.
- Token: Cek pelanggan dulu, dan kode ceknya.
- Tagihan: biaya pengelola per bulan (rupiah), dan Tanyakan jumlah bulan.
  Admin SBI per bulan hanya keterangan; angka sebenarnya datang dari cek
  tagihan.
- Aktif/Nonaktif, dan Hapus dengan konfirmasi. Mulai tahap 3, produk yang
  pernah terjual tidak bisa dihapus, hanya dinonaktifkan.

### Perbarui harga

Menampilkan hanya produk yang modal atau statusnya berubah: modal lama → baru,
harga usaha lama → baru, status SBI (gangguan, kosong, tidak ditemukan).
**Simpan perubahan** menerapkan semuanya; **Batal** tidak mengubah apa pun.
Tagihan hanya diperbarui statusnya. Kalau tidak ada yang berubah, halaman
mengatakannya.

### Salin dari usaha (`/platform/services/copy`)

1. Pilih usaha.
2. Tampil produk usaha itu yang bisa disalin, semuanya tercentang. Yang tanpa
   kode SBI atau kodenya sudah ada di pusat dihitung dan disebut, tidak bisa
   dipilih.
3. Isi untung untuk yang disalin: rupiah atau persen, pembulatan, dan biaya
   per bulan untuk tagihan. Bisa diubah per produk sesudahnya.
4. **Salin** menyimpan semuanya sekaligus atau tidak sama sekali.

Yang disalin: nama, kategori, operator, kode, modal, pengaturan token dan
tagihan. **Untung milik usaha dan data login SBI-nya tidak disalin.** Produk
usaha itu sendiri tidak berubah. Bila dua produk usaha memakai kode yang sama,
hanya yang pertama disalin.

## Aturan

- **Harga usaha** = modal + untung, dibulatkan ke atas ke kelipatan yang
  dipilih; untung persen dibulatkan ke atas ke rupiah. Aturannya sama dengan
  produk layanan usaha, dengan kode yang sama. Untung tidak boleh negatif, jadi
  harga usaha tidak pernah di bawah modal yang tercatat.
- **Harga usaha tagihan** (dipakai tahap 3) = total dari SBI + biaya pengelola
  × jumlah bulan.
- Hanya superadmin yang boleh melihat dan mengubah; perannya dibaca dari
  database. Admin usaha dan kasir tidak bisa membuka halamannya.
- Data login disimpan terenkripsi seperti akun deposit, tidak muncul di
  halaman, pesan error, atau log.
- Jumlah dibaca ketat: tempelan "1.500.000,00" ditolak, bukan salah dibaca.
- Dua tab: kode yang sama ditolak oleh database, dan Perbarui harga hanya
  mengubah modal dan status, sehingga tidak menimpa untung yang baru diubah.
- SBI tidak menjawab: pesan "Harga SBI tidak bisa diambil. Coba lagi." dan
  tidak ada yang berubah.

## Pilihan yang dipertimbangkan

| Pilihan | Kelebihan | Kekurangan |
|---|---|---|
| **A. Tabel pusat sendiri** (dipilih 2026-12-23) | Data usaha dan penjualan yang berjalan tidak tersentuh | Dua daftar produk sampai tahap 3 selesai |
| B. `service_products` tanpa pemilik | Tanpa tabel baru | Melemahkan pengaman antarusaha di `Repo` |
| C. Usaha khusus "Pengelola" | Halaman lama terpakai | Usaha palsu di monitoring dan daftar usaha |

## Rancangan teknis

### Tabel (tanpa `organization_id`)

- `central_service_accounts`: satu baris (id 1): `provider`, `credentials`
  (biner terenkripsi), waktu.
- `central_service_products`: `name`, `category`, `operator`, `provider_code`
  (wajib, unik), `provider_check_code`, `owner_check`, `ask_months`, `cost`
  (untuk tagihan: admin SBI per bulan, keterangan), `margin_type`,
  `margin_value` (untuk tagihan: biaya per bulan, selalu rupiah),
  `price_rounding`, `provider_price`, `provider_status`,
  `provider_checked_at`, `active`, waktu.

### Modul

- `Zahlungs.CentralServices`: akun (`get_account`, `save_account`, `check`),
  produk (daftar, simpan, hapus), `business_price/1`, `price_update/1` +
  `apply_price_update/2`, `copyable/2` + `copy/4`. Semua fungsi menerima
  superadmin yang bertindak.
- Dipakai ulang: adapter `Provider`, `Deposits.Credentials`, `CatalogCache`,
  `Brand`. Hitungan untung dan pencarian katalog di `Services` dipisah
  seperlunya supaya dipakai bersama, tanpa mengubah hasilnya.
- Halaman di `live/platform_live/`, memakai MD3.
- Membaca produk usaha lain hanya di `copyable/2`, dengan `skip_org_id`.

### Tes

Harga usaha (rupiah, persen, pembulatan, tagihan); kode ganda; akses admin dan
kasir ditolak; data login tidak tampil dan isian kosong mempertahankannya;
Perbarui harga menampilkan tanpa menyimpan, lalu menyimpan; SBI gagal; salin
melewati yang tanpa kode dan yang sudah ada, tidak menyalin untung, dan tidak
mengubah produk usaha. Tes tidak pernah memanggil SBI.

## Urutan setelah ini

Tahap 3: admin usaha memilih produk pusat dan menentukan harga jual, layanan
dijual lewat akun pusat dengan memotong saldo, dan koreksi serta rekonsiliasi
pindah ke pengelola.
