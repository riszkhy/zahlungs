# Profil superadmin dan saldo SBI — desain

Tanggal: 2026-12-26 · Status: disetujui 2026-12-26 · Branch `feat/profil-superadmin`

## Latar belakang

Superadmin tidak punya halaman profil: menunya disembunyikan dan
`/users/settings` menolaknya, jadi nama dan password-nya tidak bisa diganti dari
aplikasi. Cek saldo SBI sudah ada, tetapi tersembunyi di Layanan pusat → Akun
SBI.

## Yang dibuat

Halaman **Profil** (`/platform/profile`), dibuka dari menu Akun superadmin:

1. **Data akun:** nama, email, peran, terdaftar sejak.
2. **Saldo SBI:** saldo terakhir, waktu dicek, kegagalan terakhir, dan "Cek
   sekarang". Membuka halaman tidak menghubungi SBI. Kredensial, batas pengingat,
   dan saldo usaha tetap di Akun SBI, dengan tautan ke sana. Tanpa akun SBI:
   keterangan dan tautan yang sama.
3. **Ganti nama.**
4. **Ganti password:** password lama, password baru (12 sampai 72 karakter), dan
   ulangannya. Setelah berhasil, sesi lain harus masuk lagi dan halamannya yang
   masih terbuka diputus, juga di perangkat yang masuk lewat "Ingat saya".
   Peramban yang dipakai mengganti langsung mendapat sesi baru; tab lainnya
   dimuat ulang.

Di luar cakupan: ganti email (butuh kiriman email, belum aktif di produksi), data
member dari SBI (jawaban `balance` yang dibaca hanya saldonya), dan mengubah
halaman profil admin dan kasir. Tidak ada tabel baru.

## Pendekatan

- **A. Halaman sendiri di `/platform` (dipilih).** Aturan aksesnya sama dengan
  halaman platform lain, dan saldo bisa diperbarui langsung.
- B. Membuka `/users/settings` untuk superadmin: lebih sedikit kode, tetapi
  melonggarkan pintu yang sekarang menolak superadmin di semua halaman toko, dan
  saldo SBI tidak bisa ikut di sana.

## Letak kode

- `PlatformLive.Profile` (LiveView) dan `PlatformPasswordController` untuk ganti
  password: sesi baru hanya bisa ditulis lewat permintaan biasa.
- Kartu saldo dipakai bersama Akun SBI: `ZahlungsWeb.ProviderBalanceCard`.
- Bilah peringatan saldo SBI tidak tampil di Profil, seperti di Akun SBI: kartunya
  sudah menunjukkan hal yang sama.
