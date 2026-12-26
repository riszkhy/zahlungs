# Terlaris hari ini di Beranda kedai — desain singkat

Lanjutan dari `2026-12-18-beranda-kedai-design.md`. Disetujui 2026-12-18.

## Maksud

Pemilik kedai melihat di Beranda apa yang paling laku hari ini, supaya bisa
menyiapkan bahan.

## Yang dibangun

- Bagian `<section id="top-today">` "Terlaris hari ini" di Beranda admin,
  di bawah "Shift yang masih buka".
- Isi: sampai 5 baris dari `Sales.top_products(scope, hari_ini, hari_ini, 5)`
  (penjualan selesai, urut jumlah terjual), tiap baris nama, "N×" dan nilai
  penjualan (`format_money/1`). Semua yang terjual, menu maupun barang.
- Tautan "Lihat laporan →" ke `/reports/sales`.
- Kosong: "Belum ada penjualan hari ini."
- Hari ini = `LocalTime.today(scope.store)` (toko yang dipilih; jam bawaan
  saat "Semua toko", sama dengan "Penjualan hari ini").
- Muncul bila: toko yang dipilih kedai (`Stores.business_type/1 == "coffee"`),
  atau "Semua toko" dan `organizations.business_type == "coffee"`.
- Toko biasa dan kasir: tidak berubah.

## Bukan bagian dari ini

Pembaruan langsung (penjualan tidak disiarkan; dihitung saat Beranda dibuka),
toko biasa, Beranda kasir.

## Pendekatan

Memakai `Sales.top_products/4` yang sudah ada (satu query) lewat
`Home.admin_overview/2` (`top_today`: daftar, atau `nil` bila bukan kedai),
supaya Beranda tetap satu pintu baca. Query baru khusus ditolak: hasilnya sama.

## Diserahkan ke pembuat

Gaya tampilan (kelas halaman yang sekarang), letak tepat di dalam halaman.
