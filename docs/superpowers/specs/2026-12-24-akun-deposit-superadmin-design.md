# Akun deposit hanya diatur pengelola — desain

Tanggal: 2026-12-24 · Status: rancangan disetujui 2026-12-24 · Branch `feat/akun-deposit-superadmin`

## Latar belakang

Setiap admin usaha masih bisa membuat akun deposit, mengisi kredensial SBI, dan
memilih akun untuk tokonya. Sejak ada layanan pusat dan Saldo usaha, itu tidak
sesuai lagi dengan tujuan pengelola: semua usaha memakai satu deposit miliknya.

## Tujuan

1. Hanya pengelola (superadmin) yang mengubah akun deposit dan menentukan akun
   yang dipakai toko.
2. Admin usaha cukup melihat Saldo layanan.
3. Usaha yang sudah punya akun sendiri tetap berjualan tanpa terputus.

Di luar cakupan: memindahkan usaha ke layanan pusat, menjadikan layanan pusat
bawaan bagi usaha baru, menghapus akun lama, dan mengubah produk layanan.

Yang tidak boleh terjadi: admin usaha mengubah akun lewat permintaan buatan,
kredensial rahasia terlihat siapa pun, atau riwayat lama hilang.

## Pendekatan

- **A. Akun lama dipindah ke pengelola, akun baru tidak ada lagi (dipilih).**
  Sederhana dan sesuai tujuan satu deposit. Usaha tanpa akun hanya bisa menjual
  layanan lewat layanan pusat, yang masih menunggu izin SBI.
- B. Pengelola juga bisa membuat akun baru untuk satu usaha. Ada cadangan bila
  SBI menolak, tetapi pengelola harus memegang kredensial SBI usaha lain.
- C. Hanya menyembunyikan tombol. Tidak menutup permintaan buatan.

## Admin usaha

- Menu "Deposit" menjadi **"Saldo layanan"** (`/admin/service-balance`).
- Halaman Deposit (`/admin/deposits`) tetap ada untuk usaha yang punya akun,
  dibuka dari tautan "Akun deposit sendiri" di Saldo layanan dan dari Beranda
  ("Layanan perlu keputusan admin"). Tautan itu tidak muncul bagi usaha tanpa akun.
- Di sana "Akun baru" dan "Ubah" hilang, dan alamatnya tidak ada lagi. Yang
  tetap: mencatat isi ulang, mencocokkan saldo, tes koneksi, ambil saldo,
  rekonsiliasi, dan memutuskan transaksi yang ditinjau.
- Pilihan akun deposit hilang dari form toko dan dari pendaftaran cabang. Isian
  `deposit_account_id` yang tetap dikirim diabaikan. Cabang baru belum punya
  akun sampai pengelola memilihkannya.
- Keterangan di Saldo layanan untuk usaha yang tidak memakai layanan pusat:
  - punya akun: seperti sekarang;
  - tanpa akun: "Layanan belum diaktifkan untuk usaha Anda. Hubungi pengelola
    Zahlungs."
- Kasir di toko tanpa akun: "Layanan belum aktif di toko ini. Minta admin
  menghubungi pengelola Zahlungs."
- Pesan kredensial yang tidak terbaca mengarahkan ke pengelola, bukan ke form
  yang sudah tidak ada.

## Pengelola

Di halaman satu usaha (`/platform/balances/:id`), bila usaha itu punya akun, ada
baris "Akun deposit sendiri: 2 akun" dengan tombol **Atur**. Halamannya:

**`/platform/balances/:id/deposits`**
- Daftar akun: nama, Manual atau API, aktif atau nonaktif, perkiraan saldo,
  jumlah toko yang memakai, dan tombol Ubah.
- Daftar toko usaha itu, masing-masing dengan pilihan akun (yang aktif, atau
  "Tidak ada") dan tombol Simpan.
- Tanpa akun: "Usaha ini tidak punya akun deposit sendiri." Tidak ada tombol
  untuk membuat akun.

**`/platform/balances/:id/deposits/:account_id`**
- Form yang selama ini dipakai admin: nama, cara memproses, penyedia,
  kredensial, alamat callback, dan Aktif. Rahasia hanya bisa ditulis; kosong
  berarti tidak diganti. Member ID tetap tampil.
- Di bawah Aktif: "Selama nonaktif, toko yang memakai akun ini tidak bisa
  menjual layanan."

Popup "Kembali ke akun sendiri" menambahkan, untuk usaha tanpa akun: "Usaha ini
tidak punya akun deposit, jadi layanannya berhenti dijual."

## Aturan

- Peran pengelola dibaca dari database pada setiap tindakan.
- Akun dan toko dicari di dalam usaha yang dibuka; milik usaha lain dianggap
  tidak ditemukan. Akun yang dipilih untuk toko harus aktif.
- Tidak ada fungsi aplikasi untuk membuat akun deposit, dan tidak ada fungsi
  mengubahnya tanpa pengelola.
- Berlaku untuk usaha berstatus apa pun, supaya akun usaha yang dihentikan tetap
  bisa dirapikan.
- Transaksi, mutasi, dan akun lama tidak diubah. Tidak ada migrasi database.

## Uji

Tiap aturan di atas punya tes, termasuk permintaan buatan dari admin, akun milik
usaha lain, dan toko yang tetap bisa menjual setelah perubahan ini. Tes tidak
menghubungi SBI.
