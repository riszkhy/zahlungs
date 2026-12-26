# SaaS — banyak pemilik dalam satu instalasi

Status: diimplementasikan di branch `feat/saas-multi-owner`.

## Keputusan

| Hal | Keputusan |
| --- | --- |
| Pendaftaran | Terbuka untuk umum; baru aktif setelah disetujui super admin |
| Penagihan | Manual: super admin mencatat "dibayar sampai" + catatan |
| Email | Satu email = satu akun, lintas semua pemilik |
| Alamat | Satu domain untuk semua pemilik |
| Isolasi data | Satu database; tiap baris milik pemilik membawa `organization_id` |

## Model

- **Organisasi** (`organizations`) = pemilik / tenant. Status: `pending` →
  `active` atau `rejected`; `active` ↔ `suspended`; `rejected` bisa disetujui
  belakangan.
- **Milik organisasi** (kolom `organization_id`): `stores`, `users`,
  `categories`, `suppliers`, `products`, `user_logins`.
- **Mengikuti toko** (tanpa kolom sendiri): stok, shift, gerakan kas,
  penjualan. Toko selalu milik satu organisasi, jadi data ini ikut terisolasi.
- **Unik per organisasi:** SKU, barcode, nama kategori, kode toko. Kode invoice
  unik per toko. Email tetap unik se-aplikasi.

## Peran

| Role | Milik | Bisa apa |
| --- | --- | --- |
| `superadmin` | tidak ada organisasi | Hanya `/platform`: meninjau organisasi, mencatat tagihan, memantau keadaan toko, mengisi saldo usaha, menyusun layanan pusat |
| `admin` | satu organisasi | Semua toko organisasinya (pendaftar pertama = pemilik) |
| `cashier` | satu toko | Berjualan di tokonya |

## Penjaga isolasi

`Zahlungs.Repo` menolak atau menyaring otomatis:

- Query yang tabel utamanya milik organisasi **selalu** disaring ke organisasi
  aktif proses itu (`Repo.put_org_id/1`, dipasang saat `Zahlungs.Scope` dibentuk
  untuk user).
- Tanpa organisasi aktif, query itu **gagal** (bukan mengembalikan semua data).
- Query yang memang lintas organisasi (cari user by email saat login, halaman
  platform, pembersihan log) menyebutkannya dengan `skip_org_id: true`.
- Hanya tabel utama query yang diperiksa. Tabel hasil join/subquery dan data
  per toko tidak disaring di sini; "Semua toko" untuk admin disaring eksplisit
  ke toko-toko organisasinya (`Stores.store_ids/0`).

## Alur

```
/signup  → organisasi (pending) + "Toko Utama" (kode TU) + akun pemilik (admin)
         → /signup/pending          (tidak otomatis login)
login pemilik saat pending/rejected/suspended → ditolak dengan pesan yang sesuai
/platform/organizations (superadmin)
         → Setujui / Tolak / Tangguhkan / Aktifkan lagi, + catatan
         → "Dibayar sampai" + catatan tagihan
         → jumlah per status di chip filter; yang menunggu juga tampil di
           judul tab, "(2) Organisasi", dan bertambah sendiri saat ada
           pendaftar baru (halaman tidak perlu dimuat ulang)
penangguhan → sesi yang sedang terbuka berakhir pada request berikutnya
```

## Monitoring

`/platform/monitoring` (hanya super admin) membaca semua organisasi lewat
`Zahlungs.Monitoring`, dihitung saat halaman dibuka, tanpa menulis apa pun dan
tanpa memanggil provider. Yang terlihat oleh operator: keaktifan, total omzet dan
jumlah transaksi tiap toko, keadaan tagihan, jumlah layanan bermasalah, dan saldo
perkiraan akun deposit. Isi transaksi, data pelanggan, kredensial, nama kasir, dan
rincian login tidak dibaca.

Halaman publik belum punya ketentuan atau kebijakan privasi yang menyebutkan bahwa
operator melihat omzet toko. Sebaiknya pemilik toko diberi tahu sebelum fitur ini
dipakai di produksi.

## Saldo usaha

Setiap usaha punya saldo layanan yang dibayar di muka ke pengelola
(`Zahlungs.ServiceWallets`). Super admin menambah dan mengoreksinya di
`/platform/balances`; admin usaha hanya melihat saldo dan mutasi usahanya sendiri
di `/admin/service-balance`. Mutasi tidak bisa diubah atau dihapus; kesalahan
dibetulkan dengan koreksi beralasan. Penjualan layanan memotong saldo ini
hanya untuk usaha yang memakai layanan pusat (di bawah); usaha lain tetap
memakai akun depositnya sendiri.

Akun deposit milik usaha hanya diubah super admin, di
`/platform/balances/:id/deposits` (`Zahlungs.Deposits.Desk`), termasuk akun yang
dipakai tiap toko. Akun baru tidak bisa dibuat lagi: usaha yang tidak punya akun
baru bisa menjual layanan setelah dipindahkan ke layanan pusat. Admin usaha tetap
mencatat isi ulang, mencocokkan saldo, dan meninjau transaksi di akun yang ada.

Admin usaha bisa mengajukan isi saldo dengan foto bukti transfer
(`Zahlungs.TopupRequests`); saldo baru bertambah setelah super admin menyetujui.
Pengajuan tertutup selama tidak ada rekening aktif di `/platform/balances/account`.
Bukti hanya bisa dibuka admin usaha itu dan super admin.

**Layanan pusat** (`/platform/services`, `Zahlungs.CentralServices`) adalah akun
SBI dan daftar produk milik pengelola untuk semua usaha. Tabelnya tanpa
`organization_id`, jadi setiap fungsinya memeriksa peran superadmin di database.


Super admin memindahkan usaha satu per satu ke layanan pusat di
`/platform/balances/:id` (`organizations.service_source`), dan bisa
mengembalikannya; untung dan akun deposit milik usaha tetap tersimpan. Produknya
sama di keduanya: daftar pengelola, dengan untung yang diatur admin usaha di
`/admin/services`; yang berbeda modalnya (harga SBI atau harga usaha). Setelah
pindah, tiap layanan memotong Saldo usaha sebesar harga usaha, dikembalikan sekali bila
gagal. Layanan yang masih diproses selesai lewat akun yang mengirimnya.

Yang tidak pernah terlihat oleh usaha di layanan pusat: modal dan biaya
sebenarnya dari SBI, untung pengelola, dan pesan asli SBI (bisa memuat saldo akun pusat).

Koreksi, tinjauan, penandaan manual, dan rekonsiliasi layanan pusat dilakukan
super admin di `/platform/services/transactions` dan
`/platform/services/reconcile` (`Zahlungs.Services.CentralDesk`), dan Saldo usaha
mengikuti setiap perubahan status. Usaha membaca alasannya dengan sebutan
"pengelola Zahlungs". Untung pengelola dibaca di `/platform/services/profit`
(`Zahlungs.Services.CentralProfit`), dan usaha yang saldonya menipis ditandai di
`/platform/balances` menurut batasnya sendiri
(`organizations.low_balance_limit`). **Jangan pindahkan usaha sungguhan sebelum SBI memastikan**
penjualan ulang lewat satu akun boleh.

## Menjalankan

- Super admin dibuat lewat seeds: di production set
  `SEED_PLATFORM_ADMIN_EMAIL` dan `SEED_PLATFORM_ADMIN_PASSWORD` lalu `bin/seed`;
  di dev akunnya `platform@zahlungs.test`.
- Migrasi `20261013090000`–`20261013090001` membuat organisasi bawaan
  **"Organisasi Utama"** (aktif) dan memindahkan semua data lama ke sana.

## Belum ada (sengaja atau terhalang)

- **Verifikasi email pendaftar** dan reset password lewat email: mailer belum
  bisa mengirim (dependency SMTP belum terpasang). Persetujuan super admin
  menjadi satu-satunya saringan; pemilik yang lupa password belum bisa
  memulihkannya sendiri.
- **Penagihan otomatis**: tidak ada gateway, tidak ada batas paket, dan lewat
  "dibayar sampai" tidak menangguhkan otomatis (hanya diberi tanda di halaman
  platform).
- **Role pemilik terpisah dari admin**, dan pemindahan kepemilikan.
- **Super admin** tidak punya halaman profil (ganti password lewat konsol).
- **Ekspor / penghapusan data per organisasi**, CI, database test terpisah,
  backup dan pemantauan: masih pekerjaan operasional.
- Pembatas pendaftaran dan login disimpan di memori satu server.
