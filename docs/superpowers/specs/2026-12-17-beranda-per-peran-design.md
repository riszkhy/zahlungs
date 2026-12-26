# Beranda per peran — design

Status: disetujui 2026-12-17.

## Maksud

Beranda (`/home`) sekarang sama untuk admin dan kasir: kartu shift, empat kartu
angka, daftar stok menipis, pintasan. Admin perlu tahu **kondisi toko hari ini
dan apa yang harus diurus** tanpa membuka banyak halaman. Kasir perlu **mulai
bekerja** tanpa angka yang bukan urusannya. Contoh nyata: shift yang terbuka 46
hari tidak pernah diingatkan di mana pun.

## Sasaran

- Admin: ringkasan penjualan hari ini (per toko saat "Semua toko"), daftar
  **Perlu tindakan**, daftar **Shift yang masih buka**.
- Kasir: kartu shift, pintasan besar ke pekerjaannya, satu baris penjualan toko
  hari ini.

## Bukan sasaran

- Pembaruan langsung (PubSub). Angka dihitung saat halaman dibuka, seperti sekarang.
- Grafik, perbandingan dengan kemarin, target penjualan.
- Pindah penuh ke MD3 (nomor 5 dari analisa, pekerjaan sendiri). Bagian baru
  memakai komponen MD3 bila mudah; bagian lama dibiarkan.
- Pesanan meja di Perlu tindakan: itu urusan kasir di `/cashier`, yang sudah
  menampilkannya.

## Anti-sasaran

- Kasir melihat angka organisasi (piutang, review, toko lain).
- Satu query per toko atau per baris (N+1). Jumlah query tetap, apa pun jumlah tokonya.
- "Perlu tindakan" yang selalu penuh sehingga diabaikan: hanya hal yang memang
  butuh tindakan, dan tiap baris punya tautan ke tempat mengurusnya.

## Pendekatan

1. **Satu fungsi ringkasan di context baru `Zahlungs.Home`** (dipilih). Fungsi
   `admin_overview(scope)` mengumpulkan angka dari context yang ada (`Sales`,
   `Shifts`, `Services`, `Customers`, `Catalog`) dengan jumlah query tetap;
   LiveView hanya menampilkan. Mudah dites tanpa LiveView, dan aturan "apa yang
   dihitung perlu tindakan" ada di satu tempat.
2. Semua di `HomeLive.mount/3`: lebih sedikit file, tapi aturan bisnis masuk ke
   lapisan web (melanggar batas context di CLAUDE.md) dan sulit dites.
3. Halaman admin terpisah (`/admin/dashboard`): memecah satu pintu masuk jadi
   dua; tidak perlu, karena peran sudah diketahui saat mount.

## Rancangan

### Admin

Urutan dari atas:

1. Sapaan + toko (seperti sekarang). Kartu shift admin sendiri tetap ada
   (admin juga bisa berjualan).
2. **Penjualan hari ini**: total dan jumlah transaksi pada toko scope. Saat
   "Semua toko": ditambah daftar per toko (nama, total, jumlah transaksi),
   semua toko aktif organisasi, termasuk yang Rp 0, urut nama. "Hari ini" per
   toko memakai jam toko itu (`LocalTime.today(store)`).
3. **Perlu tindakan**: hanya baris yang jumlahnya > 0; kalau semuanya 0,
   tulisan "Tidak ada yang perlu diurus." Baris, urutan, dan tujuan tautan:
   1. *Shift terbuka lebih dari 24 jam* — jumlah; tautan `/shifts`. (Dihitung
      dari `opened_at` di UTC, `NaiveDateTime.utc_now/0` − 24 jam.)
   2. *Layanan menunggu dikembalikan* — `Services.list_refunds_due/1` untuk
      scope; tautan `/services`.
   3. *Layanan perlu keputusan admin* — layanan dengan `review_reason` di toko
      scope; tautan `/admin/deposits`.
   4. *Piutang lewat jatuh tempo* — jumlah pelanggan dengan sisa lewat jatuh
      tempo (`Customers.receivables_report(overdue_only: true)`, organisasi,
      bukan per toko); tautan `/reports/receivables?overdue=true`.
   5. *Stok menipis* — `Catalog.count_low_stock_products/2`; tautan
      `/reports/stock`. Daftar lima barang terendah tetap di bawahnya (sudah ada).
4. **Shift yang masih buka**: semua shift `open` di toko scope (semua toko
   organisasi saat "Semua toko"): kasir (nama, atau email), toko, sejak kapan
   (jam toko), lama terbuka; yang > 24 jam ditandai. Tiap baris tautan ke
   `/shifts/:id`. Kosong → "Tidak ada shift yang buka."
5. Kartu kecil Produk aktif dan Kategori, lalu pintasan admin (seperti sekarang).

### Kasir

1. Sapaan + kartu shift (seperti sekarang).
2. **Pintasan besar**: Kasir (`/cashier`), Layanan (`/services`), Riwayat
   layanan (`/services/history`), Komisi saya (`/commissions`). Tap target ≥ 48 px.
3. Satu baris "Penjualan toko hari ini: Rp … · N transaksi" (toko kasir).
4. Tidak ada kartu produk, stok menipis, kategori, atau Perlu tindakan.

### Aturan

- Peran dibaca dari `current_user.role` saat mount; superadmin tidak sampai ke
  `/home` (tidak berubah).
- Semua angka per toko lewat scope (`Scope.store_id/1`, `Stores.store_ids/0`
  untuk "Semua toko"); tidak ada `store_id` dari params.
- Context baru tidak memanggil `Repo` lewat skema organisasi lain; batas
  organisasi seperti di context lain.

## Diserahkan ke pembangun

- Bentuk peta yang dikembalikan `Zahlungs.Home` dan nama fungsinya.
- Query penjualan per toko (satu `GROUP BY store_id`), query jumlah review per
  toko.
- Teks persis label kecil, warna penanda (pakai token yang ada).
- Tes: context (`test/zahlungs/home_test.exs`) dan tampilan
  (`home_live_test.exs`, lewat `get/2`).
