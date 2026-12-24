# Peringatan saldo SBI pusat — desain

Tanggal: 2026-12-24 · Status: menunggu persetujuan · Branch `feat/peringatan-saldo-sbi`

## Latar belakang

Semua layanan pusat dibayar dari satu saldo: milik pengelola di SBI. Saldo itu
sekarang hanya terlihat bila pengelola menekan "Tes koneksi" di halaman Akun
SBI. Bila habis, usaha yang Saldo usahanya masih cukup tetap bisa menjual, lalu
transaksinya kemungkinan ditolak SBI dan kasir mengembalikan uang pelanggan.

## Tujuan

1. Pengelola tahu saldo SBI menipis sebelum penjualan ditolak, tanpa harus ingat
   mengeceknya.
2. Pengelola tahu bila saldonya tidak bisa dicek, supaya tidak ada peringatan
   tidak disangka berarti aman.

Di luar cakupan: kirim email atau WhatsApp, menolak penjualan saat saldo SBI
kurang, mengisi saldo SBI dari Zahlungs, riwayat dan grafik saldo, perkiraan
hari sampai habis, dan akun deposit milik usaha sendiri.

Yang tidak boleh terjadi: usaha atau kasir melihat saldo SBI, dan pengecekan
saldo memperlambat pengiriman atau penyelesaian transaksi.

## Pendekatan

- **A. Dicek berkala di latar belakang, hasil terakhir disimpan (dipilih).**
  Terpantau tanpa ada yang membuka halaman, dan halaman tidak menunggu SBI. Ada
  permintaan rutin ke SBI, hanya membaca saldo.
- B. Dicek saat halaman dibuka. Paling sederhana, tetapi halaman menunggu SBI
  sampai 15 detik dan saldo tidak terpantau di antaranya.
- C. Dibaca dari jawaban tiap transaksi (`SALDO:`). Tanpa permintaan tambahan,
  tetapi bergantung pada teks SBI dan diam bila tidak ada penjualan.

## Pengecekan

- Tiap 10 menit, dan sekali tidak lama setelah server menyala.
- Hanya bila akun SBI sudah diisi **dan** ada usaha aktif yang memakai layanan
  pusat. Selain itu SBI tidak dihubungi.
- Berjalan di prosesnya sendiri, terpisah dari pengecek status transaksi, supaya
  SBI yang lambat tidak menahan penyelesaian transaksi.
- **Berhasil:** saldo dan waktunya disimpan, tanda gagal dihapus.
- **Gagal** (tidak menjawab, ditolak, kredensial tidak terbaca): saldo terakhir
  dan waktunya tetap. Yang disimpan adalah pesan gagal terbaru dan waktu gagal
  yang pertama sejak keberhasilan terakhir.
- Menyimpan akun SBI menghapus saldo terakhir dan tanda gagal, karena akunnya
  bisa berbeda. Hasil pengecekan yang dimulai dengan kredensial lama dibuang.

## Aturan tanda

Diperiksa berurutan, dan hanya satu yang tampil:

| Tanda | Syarat |
|---|---|
| (tidak ada) | akun belum diisi, atau tidak ada usaha aktif pada layanan pusat |
| Tidak bisa dicek | gagal terus selama 1 jam atau lebih |
| Habis | saldo terakhir 0 atau minus |
| Menipis | saldo terakhir di bawah batas |
| (tidak ada) | selain itu, atau saldo belum pernah dicek |

- Batas: rupiah bulat, 0 sampai 1.000.000.000, bawaan Rp 500.000. Batas 0
  berarti hanya tanda Habis yang bisa muncul.
- Ini hanya peringatan. Penjualan berjalan seperti sekarang.

## Yang dilihat pengelola

### Bilah di atas semua halaman pengelola

```
⚠ Saldo SBI menipis: Rp 320.000 · dicek 14.20                       [Lihat]
⛔ Saldo SBI habis: Rp 0 · dicek 14.20                               [Lihat]
⚠ Saldo SBI tidak bisa dicek sejak 13.20 · terakhir Rp 320.000,     [Lihat]
  dicek 13.10
```

- Menipis dan Tidak bisa dicek berwarna peringatan, Habis merah. Ikon dan kata
  selalu ada, jadi tidak bergantung pada warna.
- Jam dalam zona waktu bawaan. Bila bukan hari ini, tanggalnya ikut ditulis.
- Tanpa saldo terakhir, bagian "terakhir ..." tidak ditulis.
- "Lihat" membuka Akun SBI. Di halaman Akun SBI sendiri bilah tidak tampil,
  karena isinya sudah ada di sana.
- Bilah mengikuti perubahan langsung selagi halaman terbuka. Bilah tidak bisa
  ditutup; hilang sendiri setelah saldonya cukup.

### Halaman Akun SBI

```
Saldo SBI            Rp 320.000   [Menipis]
Dicek 24 Des 2026 14.20                          [Cek sekarang]
Ingatkan bila di bawah Rp 500.000 · Ubah

Saldo usaha yang bisa terpakai      Rp 1.250.000
Jumlah saldo semua usaha aktif di layanan pusat. Bila lebih besar dari
saldo SBI, saldo SBI bisa habis lebih dulu.
```

- **Cek sekarang** menggantikan "Tes koneksi": pengecekan yang sama dan hasilnya
  ikut disimpan. Bisa dipakai walaupun belum ada usaha di layanan pusat.
- Bila pengecekan terakhir gagal, pesannya langsung ditampilkan di sini tanpa
  menunggu satu jam, dengan petunjuk "Periksa kredensial dan alamat IP server di
  SBI."
- Bila belum pernah dicek: "Belum dicek."
- **Ubah** membuka popup satu isian, sama seperti batas Saldo layanan milik
  admin usaha, termasuk cara membaca angkanya.
- Saldo usaha yang minus dihitung 0 dalam jumlah pembanding. Pembanding ini
  hanya informasi, tidak memunculkan tanda.

## Hak akses

Membaca saldo, mengecek sekarang, dan mengubah batas hanya untuk superadmin,
menurut peran di database. Pengecekan berkala tidak punya pengguna dan tidak
mengembalikan saldo kepada siapa pun. Kredensial tidak pernah masuk log.

## Data

Satu migrasi pada `central_service_accounts`, bisa dibatalkan, tanpa tabel baru:

| Kolom | Jenis | Isi |
|---|---|---|
| `low_balance_limit` | desimal 15,2, wajib, bawaan 500000 | batas |
| `balance` | desimal 15,2, boleh kosong | saldo terakhir |
| `balance_checked_at` | waktu UTC, boleh kosong | pengecekan berhasil terakhir |
| `balance_failing_since` | waktu UTC, boleh kosong | gagal sejak |
| `balance_error` | teks, boleh kosong | pesan gagal terbaru |

Mengganti kredensial mempertahankan batasnya.

## Letak kode (untuk pelaksana)

- `Zahlungs.CentralServices`: pengecekan (satu fungsi untuk berkala dan tombol),
  aturan tanda sebagai fungsi murni, mengubah batas, dan siaran perubahan.
- Proses berkala baru di sebelah `Services.StatusChecker`, dimatikan di tes lewat
  konfigurasi.
- Bilah dipasang sekali untuk semua halaman pengelola lewat `on_mount` pada
  `live_session` pengelola dan layout, bukan disalin ke tiap halaman.
- Perubahan sumber layanan satu usaha juga menyiarkan perubahan, karena bisa
  memunculkan atau menghapus bilah.

## Pengujian

- Tanda: tepat di batas, satu rupiah di bawah, 0, minus, batas 0, belum dicek,
  gagal 59 dan 60 menit, tanpa usaha di layanan pusat.
- Pengecekan: berhasil, tidak menjawab, ditolak, kredensial tidak terbaca, gagal
  berulang tidak menggeser waktu gagal pertama, berhasil setelah gagal.
- SBI tidak dihubungi tanpa akun atau tanpa usaha aktif di layanan pusat.
- Akun diganti di tengah pengecekan: hasil lama tidak tersimpan.
- Batas: ditolak untuk selain superadmin, minus, pecahan, dan terlalu besar.
- Bilah: tiap tanda, mengikuti siaran, tidak ada di Akun SBI maupun di halaman
  usaha.
- Tes tidak pernah menghubungi SBI asli.

## Keputusan yang diambil saat menulis

- "Tidak bisa dicek" didahulukan dari Menipis dan Habis, karena angkanya sudah
  tidak bisa dipercaya. Saldo terakhir tetap disebut.
- Gagal dihitung dari waktu gagal pertama, bukan umur saldo terakhir, supaya
  server yang baru menyala setelah lama mati tidak langsung memberi peringatan.
- "Tes koneksi" dan "Cek sekarang" dijadikan satu tombol karena pekerjaannya sama.

## Yang belum dipastikan

Permintaan saldo ke SBI tiap 10 menit belum pernah dicoba dengan akun asli. Bila
SBI membatasi jumlah permintaan, jaraknya diubah di satu tempat.
