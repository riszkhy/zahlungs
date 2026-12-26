# Rekening tujuan untuk Transfer

Tanggal: 2026-12-15 · Branch: `feat/rekening-transfer` (dari `master`)

## Maksud

Saat pelanggan membayar dengan Transfer, kasir harus menyebut rekening yang
benar, dan pemilik ingin mencocokkan mutasi bank dengan transaksi. Sekarang
Transfer hanya label (`payment_method: "transfer"` di penjualan, pelunasan
piutang dan Layanan); belum ada nomor rekening di mana pun.

Bukan bagian: cek mutasi otomatis atau API bank (Zahlungs tetap hanya
mencatat), rekening per cabang, rekening untuk QRIS/Kartu.

## Pendekatan

- **Daftar rekening per organisasi, rekening yang dipakai disalin ke
  transaksi** ← dipilih. Kasir tahu ke mana uangnya, riwayat tetap benar
  walau rekening diganti, pemilik bisa memilah per rekening.
- Satu teks bebas "info rekening" yang hanya ditampilkan: paling ringan, tapi
  transaksi tidak tahu rekening mana yang menerima uang.
- Rekening per cabang: belum diminta; daftar per organisasi bisa diberi cabang
  nanti.

## Yang disetujui pemilik produk

1. Di halaman **Metode pembayaran**, di bawah Transfer: daftar rekening (nama
   bank, nomor rekening, atas nama). Admin menambah, mengubah, menonaktifkan.
   Satu daftar untuk satu organisasi.
2. Transfer hanya bisa dipakai kalau ada minimal satu rekening aktif.
3. Saat Transfer dipilih di Kasir, Layanan atau pelunasan piutang, popup
   konfirmasi menampilkan rekening tujuan dengan tombol salin. Lebih dari satu
   rekening: kasir memilih rekening yang dipakai pelanggan.
4. Rekening yang dipilih disalin ke transaksi; riwayat tidak berubah kalau
   rekeningnya diubah nanti.
5. Struk dan detail menulis "Transfer ke BCA 1234567890 a.n. Toko Contoh";
   pemilik bisa melihat jumlah per rekening.
6. Zahlungs tetap hanya mencatat.

## Keputusan penulis

**Data.**
- Tabel baru `transfer_accounts` (owned, `organization_id`): `bank_name`
  (1-50), `account_number` (disimpan angka saja; spasi dan `-` dibuang;
  5-20 digit), `account_holder` (1-100), `active` (bawaan `true`),
  timestamps. Tidak dihapus, hanya dinonaktifkan. Nomor yang sama boleh
  muncul sekali per organisasi (per bank + nomor).
- `sales`, `customer_payments`, `service_transactions` mendapat
  `transfer_account_id` (nullable, `on_delete: nilify_all`) dan `transfer_to`
  (teks salinan, mis. `BCA 1234567890 a.n. Toko Contoh`). Terisi hanya untuk
  metode `transfer`.
- Konteks baru `Zahlungs.TransferAccounts`: `list/1` (`active_only:`),
  `create/2`, `update/3`, `set_active/3` (admin, peran dari database),
  `label/1` (teks salinan).

**"Transfer aktif" = centang Transfer + minimal satu rekening aktif.**
`Organizations.payment_methods/1` tidak memasukkan `transfer` kalau tidak ada
rekening aktif, jadi semua layar dan pemeriksaan server ikut dengan sendirinya.
Akibatnya organisasi lama yang sudah mencentang Transfer tidak melihat Transfer
di kasir sampai admin menambahkan rekening. Menyimpan centang Transfer tanpa
rekening tidak ditolak; halamannya memberi peringatan "Transfer belum tampil di
kasir: tambahkan rekening aktif."

**Server.** `Sales.create_sale/3`, `Customers.receive_payment/3`,
`Services.record/3` dengan metode `transfer` butuh `transfer_account_id`
rekening aktif milik organisasi; selain itu `{:error, :transfer_account_required}`
(tidak ada/kosong) atau `{:error, :transfer_account_off}` (tidak aktif / milik
organisasi lain). Rekening dikunci dan dibaca di transaksi yang sama, lalu
`transfer_to` disalin. Metode lain mengabaikan `transfer_account_id`.

**Layar (Kasir, Layanan, panel Piutang).**
- Satu rekening aktif: otomatis terpilih. Lebih dari satu: chip per rekening
  muncul di bawah pilihan metode; tombol bayar mati sampai satu dipilih.
- Popup konfirmasi menampilkan bank, nomor (besar, dengan tombol salin dari
  fitur salin nomor), dan atas nama.
- Ditolak karena rekening baru dinonaktifkan: pesan "Rekening tujuan ini tidak
  aktif. Pilih yang lain.", daftar dibaca ulang, keranjang tetap.

**Halaman Metode pembayaran.** Di bawah baris Transfer: daftar rekening
(bank · nomor · atas nama · status), tombol "Tambah rekening", "Ubah",
"Nonaktifkan"/"Aktifkan". Formulir di `md_dialog`. Tetap satu halaman
`/admin/payment-methods`.

**Struk dan detail.** Struk penjualan, struk layanan, struk pelunasan dan
detail penjualan di `/sales`: baris "Ke" berisi `transfer_to` di bawah "Cara
bayar" untuk transaksi transfer.

**Per rekening.** Halaman detail shift menampilkan "Transfer per rekening":
jumlah per `transfer_to` dari penjualan `completed`, layanan `success` dan
pelunasan yang tidak dibatalkan di shift itu. Laporan periode per rekening
belum.

**Tes** memakai bank dan nomor buatan (mis. `Bank Contoh`, `1234567890`),
tidak pernah data dari database dev.
