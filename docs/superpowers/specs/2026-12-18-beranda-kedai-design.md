# Beranda kedai: pesanan meja dan pintasan kasir — desain singkat

Lanjutan dari `2026-12-17-beranda-per-peran-design.md`. Disetujui 2026-12-18.

## Maksud

Di kedai, pesanan pelanggan dari QR meja yang belum diambil kasir tidak boleh
terlewat, dan kasir tidak perlu tombol untuk fitur yang tidak dipakai tokonya.

## Yang dibangun

**1. "Perlu tindakan" (admin): pesanan meja menunggu.**
- Baris baru, paling atas: "Pesanan meja menunggu" dengan jumlah pesanan
  berstatus `new` di toko scope (semua toko organisasi saat "Semua toko").
- Bila pesanan tertua menunggu lebih dari 10 menit, baris diberi
  "· terlama N mnt" (memakai `HomeLive.duration_label/1`).
- Tautan `/cashier?pesanan=1`. Tampil hanya bila jumlahnya > 0, jadi toko
  biasa tidak pernah melihatnya.

**2. Pintasan kasir.**
- Kasir: selalu.
- Pesanan meja (N): hanya di toko kedai (`Stores.business_type/1 == "coffee"`),
  N = pesanan `new` toko itu; tautan `/cashier?pesanan=1`.
- Layanan, Riwayat layanan, Komisi saya: hanya bila toko kasir punya akun
  deposit aktif (`Deposits.active_account?(store.deposit_account_id)`), juga
  di toko biasa.
- Penjualan (`/sales`): bila tokonya tidak punya akun deposit aktif.
- Urutan: Kasir, Pesanan meja, lalu Layanan/Riwayat layanan/Komisi saya atau
  Penjualan.

**3. `/cashier?pesanan=1`** membuka panel "Pesanan meja" saat layar dimuat
(hanya berpengaruh di toko kedai dengan shift terbuka; di tempat lain
diabaikan).

**4. Angka langsung berubah.** Beranda (terhubung) berlangganan
`TableOrders.subscribe/1` untuk toko yang dilihatnya (toko scope, atau setiap
toko organisasi saat "Semua toko"; toko biasa tidak pernah menyiarkan apa pun;
kasir: tokonya bila kedai)
dan menghitung ulang angka pesanan meja saat `{:table_orders_changed, _}`.

## Bukan bagian dari ini

Menu terlaris, pengingat atur meja, label "Menu aktif", MD3 untuk Beranda.

## Pendekatan

Satu cara yang masuk akal: satu fungsi baca di `TableOrders`
(`waiting(scope, now)` → `%{count, oldest_seconds}`, satu query agregat), dipakai
`Home.admin_overview/2` dan pintasan kasir. Alternatif memakai
`list_open/1` ditolak: itu per shift kasir, bukan per toko, dan memuat item.

## Diserahkan ke pembuat

Nama fungsi dan bentuk data internal, gaya tampilan (mengikuti kelas halaman
yang sekarang).
