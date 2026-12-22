# Pengajuan isi saldo — desain

Tanggal: 2026-12-23 · Status: disetujui 2026-12-23 · Branch `feat/pengajuan-saldo`
(dibuat di atas `feat/saldo-usaha`)

## Latar belakang

Saldo usaha (`2026-12-22-saldo-usaha-design.md`) sekarang hanya bisa ditambah
superadmin, setelah usaha memberi tahu lewat jalan lain bahwa ia sudah
transfer. Bagian ini semula ada di tahap 4 dan dimajukan atas permintaan.

Penjualan layanan **belum** memotong saldo sampai tahap 3. Pengaman agar usaha
tidak mentransfer terlalu dini: pengajuan baru muncul setelah superadmin mengisi
rekening tujuan. Disarankan mengisinya setelah tahap 3 selesai.

## Tujuan

1. Admin usaha mengajukan isi saldo dengan bukti transfer dan melihat
   statusnya.
2. Superadmin memeriksa bukti, lalu menyetujui atau menolak; saldo bertambah
   hanya oleh persetujuan itu.
3. Buku saldo tetap hanya berisi uang yang sudah diterima.

Di luar cakupan: pembayaran otomatis (QRIS, virtual account), pemberitahuan
lewat WhatsApp atau email, peringatan saldo menipis, laporan keuntungan, dan
perubahan pada penjualan layanan.

## Yang dilihat admin usaha

Di **Saldo layanan** (`/admin/service-balance`) ada tombol **Ajukan isi saldo**:

```
Transfer ke: Bank Contoh 1234567890
             a.n. Pengelola Contoh      [Salin]
Jumlah        [ 1.000.000 ]
Bukti transfer [ Pilih foto ]
Catatan (opsional)
                       [Batal] [Kirim pengajuan]
```

Daftar **Pengajuan** di atas Mutasi, terbaru dulu, 25 per halaman:

```
23 Des 2026 10:15  Rp 1.000.000   Menunggu    [Lihat bukti] [Batalkan]
22 Des 2026 09:00  Rp 500.000     Disetujui Rp 450.000
                                  yang masuk hanya 450.000
20 Des 2026 14:30  Rp 200.000     Ditolak
                                  uang belum masuk
```

- Tombol tidak tampil selama belum ada rekening tujuan. Pengajuan yang sudah
  ada tetap terlihat.
- Status berubah sendiri di halaman yang terbuka.
- Siapa yang memutuskan ditulis "Pengelola Zahlungs".
- Kasir tidak bisa membuka halaman ini (aturan admin yang sudah ada).

## Yang dilihat superadmin

Di **Saldo usaha** (`/platform/balances`):

- Bagian **Pengajuan (N)** di atas daftar usaha: semua yang menunggu, terlama
  dulu, dengan nama usaha, jumlah, dan waktu. Bertambah sendiri; jumlahnya juga
  tampil di judul tab.
- **Periksa** membuka popup: bukti, jumlah yang diajukan, catatan, nama dan
  status usaha, serta pengajunya.
  - **Setujui**: jumlah yang masuk (terisi sesuai pengajuan). Bila diubah,
    alasan wajib. Dilanjutkan konfirmasi dengan saldo sebelum dan sesudah,
    seperti Tambah saldo.
  - **Tolak**: alasan wajib.
- **Rekening tujuan** (`/platform/balances/account`): daftar rekening
  untuk semua usaha (diubah 2026-12-23, semula satu rekening). Formulir (bank,
  nomor, atas nama) menambah rekening lalu kosong lagi; di daftar ada Ubah dan
  Nonaktifkan/Aktifkan, tanpa hapus. Tanpa rekening aktif, pengajuan baru
  tertutup. Bila lebih dari satu yang aktif, admin usaha memilih di popup
  rekening yang ia transfer.

Halaman satu usaha juga menampilkan pengajuannya, termasuk yang sudah
diputuskan.

## Aturan

- Yang mengajukan dan membatalkan: **admin** usaha itu, usaha **aktif**. Yang
  memutuskan dan mengatur rekening: **superadmin**. Peran dan usaha dibaca dari
  database, bukan dari sesi atau parameter.
- Jumlah: rupiah bulat, 1 sampai 1.000.000.000, dengan pembacaan input uang yang
  sama seperti popup saldo (`data-strict`, "tulis seperti 1.500.000").
- Bukti wajib: satu foto JPEG, PNG, atau WebP, dinilai dari isinya, paling besar
  2 MB. Browser mengecilkannya sampai sisi terpanjang 1600 px supaya tulisan
  masih terbaca (foto produk 800 px). PDF tidak diterima.
- Catatan dan alasan paling panjang 200 karakter.
- Paling banyak **3 pengajuan menunggu** per usaha.
- Status: `pending` → `approved` | `rejected` | `cancelled`, lalu final. Yang
  salah disetujui dibetulkan dengan Koreksi di buku saldo.
- Persetujuan dan mutasinya satu transaksi, jadi satu pengajuan menambah saldo
  tepat sekali walau disetujui dari dua tab.
- Usaha yang ditangguhkan setelah mengajukan: tidak bisa disetujui (aturan
  Tambah saldo), tetap bisa ditolak.
- Rekening tujuan disalin ke pengajuan seperti yang tampil di popup, jadi
  perubahan rekening, juga selagi admin mentransfer, tidak mengubah riwayat.

## Bukti transfer bersifat pribadi

Foto produk bisa dibuka siapa saja yang tahu alamatnya; bukti transfer memuat
nama dan rekening orang, jadi:

- Disimpan di `<uploads_dir>/topup_proofs/<organization_id>/<32 hex>.<ext>`.
  Endpoint hanya melayani `/uploads/products/...`, jadi folder ini tidak
  terbuka.
- Dibuka lewat `/admin/service-balance/requests/:id/proof` (admin usaha itu) dan
  `/platform/balance-requests/:id/proof` (superadmin). Selain itu 404. Jawabannya
  `private, no-store` dan `nosniff`.
- Bukti tidak dihapus setelah diputuskan: itu catatan keuangan. Foldernya ikut
  cadangan `UPLOADS_DIR`.
- Pengajuan yang gagal disimpan tidak meninggalkan berkas.

## Cara membangun

| Cara | Untung | Rugi |
| --- | --- | --- |
| **A. Tabel pengajuan sendiri** (dipilih) | Buku saldo hanya berisi uang yang benar-benar masuk | Satu tabel tambahan |
| B. Mutasi berstatus "menunggu" di buku saldo | Tanpa tabel pengajuan | Buku saldo tercampur uang yang belum tentu ada |
| C. Bukti lewat WhatsApp | Paling cepat jadi | Tidak ada status dan riwayat; saldo tetap diketik manual |

### Tabel

`wallet_topup_requests`: `organization_id`, `amount`, `proof` (nama berkas),
`note`, `transfer_to` (salinan rekening), `status`, `requested_by_id`,
`decided_by_id`, `decided_at`, `decision_note`, `entry_id` (mutasi hasil
persetujuan, unik), waktu. Indeks `(organization_id, id)` dan `(status, id)`.
Jumlah yang disetujui dibaca dari mutasinya.

`topup_accounts`: `bank_name`, `account_number` (5-20 angka, unik per bank),
`account_holder`, `active`. Tanpa `organization_id`. `transfer_accounts` tidak dipakai karena itu rekening milik
usaha untuk pelanggannya.

### Modul

- `Zahlungs.TopupRequests`: `submit/3`, `cancel/2`, `approve/4`, `reject/3`,
  daftar dan hitungan untuk kedua pihak, `proof_path/2`, `subscribe`.
- `approve/4` mengunci pengajuan, memastikan masih menunggu, lalu memakai
  penulis saldo yang sama di `Zahlungs.ServiceWallets`. Saldo tidak pernah
  ditulis dari tempat lain. Pesan ke halaman dikirim setelah transaksi berhasil.
- Batas 3 dihitung sambil mengunci baris `organizations`, supaya dua kiriman
  bersamaan tidak lolos keduanya.
- Pengenal jenis foto dan penyimpanannya memakai aturan `Catalog.Photos`;
  bagian yang sama dipindahkan ke satu tempat, tanpa mengubah foto produk.

## Pengujian

- Setujui dua kali, atau setujui setelah ditolak atau dibatalkan: saldo berubah
  paling banyak sekali.
- Jumlah berbeda tanpa alasan, tolak tanpa alasan: ditolak.
- Kasir, admin usaha lain, dan sesi yang mengaku superadmin: tidak bisa
  mengajukan atas nama usaha lain, memutuskan, atau membuka bukti.
- Pengajuan ke-4 ditolak; setelah satu diputuskan bisa lagi.
- Berkas bukan gambar, terlalu besar, atau tanpa bukti: ditolak, tanpa berkas
  tertinggal.
- Tanpa rekening tujuan: tidak ada tombol, dan kiriman langsung ditolak.
- Usaha ditangguhkan sebelum disetujui.
- Klik ganda pada Kirim dan Setujui hanya berlaku sekali.
- Halaman kedua pihak ikut berubah saat ada pengajuan atau keputusan.

## Dampak

- Satu migrasi, dua tabel baru yang kosong; tabel lama tidak diubah.
- Tanpa dependency baru.
- Dokumen: `CLAUDE.md`, `docs/IA.md`, `docs/SAAS-multi-pemilik.md`, dan
  `docs/DEPLOYMENT.md` (folder bukti ikut cadangan dan tidak boleh dilayani
  langsung oleh reverse proxy).
