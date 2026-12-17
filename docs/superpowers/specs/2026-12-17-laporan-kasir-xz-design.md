# Laporan kasir X/Z per shift (cetak thermal 58 mm)

Tanggal: 2026-12-17 · Branch: `feat/laporan-kasir` (dari `master`)

## Maksud

Kasir dan pemilik butuh selembar laporan laci yang bisa dicetak di printer
struk: **X** di tengah shift (posisi laci sementara, shift tetap jalan) dan
**Z** saat tutup shift (angka final, kas dihitung, selisih), untuk serah terima
laci dan disimpan bersama uang setoran. Sekarang angkanya sudah dihitung
(`Shifts.shift_summary/1`, `transfer_totals/1`) tapi hanya tampil di layar,
non-tunai digabung, dan retur/void/diskon per shift tidak dirangkum.

Tahap ini: **per shift**. Tahap berikut (spec sendiri): **Z harian per toko**
(semua kasir satu tanggal).

Bukan bagian: produk terlaris, komisi kasir di slip, cetak otomatis ke printer
(tetap lewat dialog cetak browser), PDF.

## Pendekatan

- **Halaman cetak per shift dengan rincian lengkap** ← dipilih (opsi B analisis
  BA): satu halaman bergaya struk, lebar 58 mm, judul X atau Z menurut status
  shift; angka dari satu fungsi baru di `Shifts`.
- Hanya mencetak ringkasan yang ada (opsi A): murah, tapi non-tunai tetap satu
  angka dan retur/diskon tidak ada.
- Z harian toko (opsi C): tahap berikutnya.

## Yang diputuskan pemilik produk

1. Laporan X/Z. 2. Printer thermal **58 mm**. 3. **Per shift dulu**, Z harian
toko menyusul.

## Keputusan pembuat (bisa dikoreksi)

- **Siapa:** pemilik shift (kasir) dan admin; sama seperti detail shift
  (`/shifts/:id`): kasir hanya shift miliknya. X boleh dicetak kasir kapan saja
  selama shiftnya buka.
- **Layanan PPOB ikut** di slip yang sama (bagian "Layanan"), karena uangnya
  masuk laci yang sama; komisi tidak.
- **Tanda tangan:** dua baris "Kasir" dan "Supervisor" di bawah. Tanpa produk
  terlaris.

## Rancangan

### Data: `Shifts.shift_report(shift)`

Satu fungsi baru, memakai aturan yang sama dengan `shift_summary/1` (penjualan
yang dihitung = `completed` atau `adjusted_after_shift_close`), mengembalikan
semua isi `shift_summary/1` ditambah:

- `gross`: jumlah harga normal sebelum promo dan diskon; `promo_discount`
  (jumlah `sale_items.discount`); `manual_discount` (`sales.discount`); `tax`;
  `net` = total penjualan.
- `by_method`: total per metode `cash`, `qris`, `card`, `transfer`, `credit`
  (piutang dengan uang mukanya), hanya metode yang ada isinya.
- `transfers`: `transfer_totals/1` (per rekening).
- `returns` dan `voids`: jumlah dan rupiah penjualan shift ini yang diretur /
  di-void (termasuk yang sesudah shift tutup).
- `cash_out_by_category`: kas keluar per jenis (`cash_drop` Setor brankas,
  `expense` Pengeluaran, `consignment_payment` Bayar konsinyasi, `refund`
  Refund, `deposit_topup` Top-up deposit, `customer_refund` Kembalian lebih
  bayar).
- `expected_cash` sama persis dengan `shift_summary/1` (dites).

### Halaman `/shifts/:id/print`

- Controller biasa (seperti struk penjualan), tanpa layout aplikasi; CSS lebar
  58 mm (`@page { size: 58mm auto; margin: 0 }`, isi ±48 mm), huruf monospace
  kecil, baris label–angka rata kanan; cetak lewat tombol "Cetak" (tidak ikut
  tercetak).
- Judul: **LAPORAN X (sementara)** bila shift masih buka, **LAPORAN Z (tutup
  shift)** bila sudah tutup. X diberi catatan "Bukan laporan akhir".
- Isi berurutan: toko (nama, alamat), nomor shift, kasir, jam buka, jam tutup
  (Z), dicetak pada (waktu lokal toko); Penjualan (transaksi, kotor, promo,
  diskon, pajak, bersih); Per metode (+ rincian transfer per rekening); Retur /
  void; Pelunasan piutang; Layanan; Kas (modal, + tunai masuk, − kas keluar per
  jenis, = kas seharusnya; Z: kas dihitung dan selisih "lebih"/"kurang");
  Catatan tutup shift (Z); tanda tangan.
- Shift toko lain / kasir lain → 404 seperti detail shift.

### Tombol

- `/cashier`: di popup Tutup shift **"Cetak laporan X"**; setelah tutup shift
  berhasil, tombol **"Cetak laporan Z"** di layar (shift yang baru ditutup).
- `/shifts/:id`: **"Cetak laporan X"** atau **"Cetak laporan Z"** menurut
  status.
- Semua membuka tab baru.

## Yang diserahkan ke pembuat

Susunan modul (fungsi di `Shifts` atau modul kecil `Shifts.Report`), gaya CSS,
cara menampilkan tombol Z setelah tutup shift.
