# Metode pembayaran per organisasi

Tanggal: 2026-12-15 · Branch: `feat/metode-pembayaran` (dari `master`)

## Maksud

Admin tiap organisasi memilih metode bayar yang dipakai usahanya. Organisasi
yang baru mendaftar mulai dengan **Tunai** saja, supaya kasir pemilik baru
tetap sederhana. Sekarang tiga tempat memakai daftar tetap yang berbeda: kasir
barang (Tunai, Piutang), Layanan dan pelunasan piutang (Tunai, QRIS, Kartu,
Transfer). Hitungan laci, shift dan retur untuk non-tunai sudah benar; yang
kurang hanya pengaturannya.

Bukan bagian: metode dengan nama sendiri (mis. "GoPay"), pengaturan per
cabang, pemrosesan pembayaran (QRIS dan kartu hanya dicatat).

## Pendekatan

- **Satu pengaturan per organisasi untuk ketiga tempat** ← dipilih. Satu
  halaman, satu arti.
- Per tempat (kasir / Layanan / pelunasan): lebih rinci, tapi membingungkan
  dan belum ada yang memintanya.
- Per cabang: metode bayar jarang berbeda antar cabang; bisa menyusul.

## Yang disetujui pemilik produk

1. Halaman **"Metode pembayaran"** di menu Admin (khusus admin): Tunai (selalu
   aktif), QRIS, Kartu, Transfer, Piutang, dan Simpan. Keterangan: "Berlaku di
   semua cabang: Kasir, Layanan, dan pelunasan piutang."
2. **Organisasi baru: Tunai saja. Organisasi yang sudah ada: semua aktif.**
3. Tunai tidak bisa dimatikan.
4. Metode yang mati **hilang** dari layar, bukan abu-abu, dan **ditolak
   server**, juga dari layar yang belum dimuat ulang.
5. Mematikan Piutang hanya menghentikan piutang baru; utang yang ada tetap
   bisa dilunasi.
6. Transaksi, struk dan laporan lama tidak berubah.
7. Halaman depan: QRIS, kartu dan transfer bisa dicatat setelah diaktifkan.

## Keputusan penulis

- Disimpan sebagai empat kolom boolean di `organizations` (`accepts_qris`,
  `accepts_card`, `accepts_transfer`, `accepts_credit`), bawaan `false`;
  migrasi mengisi `true` untuk organisasi yang ada. Bisa dibalik.
- Piutang hanya untuk kasir barang; Layanan dan pelunasan memakai Tunai +
  QRIS/Kartu/Transfer yang aktif.
- Kalau hanya satu metode tersedia, pilihan "Payment method" tidak
  ditampilkan.
- Tombol panel **Piutang** (pelunasan) di kasir tampil kalau Piutang aktif
  atau organisasi punya pelanggan, supaya utang lama tetap bisa dilunasi.
- Transaksi yang ditolak karena metodenya baru dimatikan: pesan "Metode
  pembayaran ini tidak aktif. Pilih yang lain.", pilihan dibaca ulang, kembali
  ke Tunai; keranjang atau isian tetap ada.
- Peran admin dibaca dari database saat menyimpan.
- Retur, pembatalan dan pengembalian layanan tidak memeriksa pengaturan ini.
