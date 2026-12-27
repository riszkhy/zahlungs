# Untung bawaan untuk produk layanan pusat — desain

Tanggal: 2026-12-27 · Status: disetujui 2026-12-27 · Branch `feat/untung-bawaan`

## Latar belakang

Usaha yang baru dipindahkan ke layanan pusat belum bisa menjual apa pun: adminnya
harus mengatur untung tiap produk dulu. Pemilik produk ingin produk pusat langsung
dijual tanpa langkah itu, dan memilih (2026-12-27) memakai **untung bawaan** yang
diisi superadmin, bukan menjual persis seharga harga usaha (untung usaha Rp 0).

## Tujuan

1. Begitu usaha memakai layanan pusat, semua produk pusat yang aktif langsung ada di
   kasir, termasuk produk yang ditambahkan pengelola kemudian.
2. Harga produk yang belum diatur admin = harga usaha + untung bawaan. Harga usaha
   atau untung bawaan berubah, harganya ikut berubah.
3. Admin usaha melihat angka bawaannya, dan pilihannya sendiri tidak pernah tertimpa.

Di luar cakupan: untung bawaan per kategori atau per usaha, dalam persen, atau dengan
pembulatan; pemberitahuan ke admin saat angkanya berubah; peringatan bila komisi
kasir lebih besar dari untung.

Yang tidak boleh terjadi:

- Harga atau pilihan jual usaha dengan akun deposit sendiri berubah.
- Produk yang dihentikan admin dijual lagi dengan sendirinya.
- Harga berubah hanya karena versi baru dipasang.
- Usaha melihat modal SBI atau untung pengelola.

## Pendekatan

- **A. Dihitung saat dibaca; baris produk usaha dibuat saat pertama dibutuhkan** ←
  dipilih. Daftar kasir = semua produk pusat aktif, digabung dengan yang sudah
  punya baris. Tidak ada salinan yang bisa tertinggal, dan produk pusat yang belum
  pernah dipakai tetap bisa dihapus pengelola.
- B. Baris dibuatkan untuk semua usaha saat dipindahkan dan saat produk ditambah.
  Layar kasir hampir tidak berubah, tetapi ada banyak pintu yang harus ingat
  membuatnya, dan semua produk pusat langsung tidak bisa dihapus lagi.
- C. Pengelola menekan tombol "isi untung semua usaha". Paling sederhana, tetapi
  produk baru tetap tidak muncul sampai tombolnya ditekan lagi.

## Rancangan

### Superadmin: mengisi angkanya

Di **Layanan pusat**, di bawah tombol-tombolnya:

```text
Untung bawaan usaha: Rp 1.000                                   [Ubah]
Untuk produk yang belum diatur admin usaha. Tagihan: per bulan.
```

- Satu angka rupiah bulat, Rp 0 sampai Rp 100.000. Hanya superadmin, dengan peran dari
  database.
- **Belum diisi** (keadaan awal setelah versi ini dipasang) berarti seperti sekarang:
  produk yang belum diatur tidak dijual. Rp 0 berbeda dari belum diisi: dijual persis
  seharga harga usaha.
- Menyimpan lewat konfirmasi: angka lama dan baru, serta jumlah usaha di layanan
  pusat yang terkena. Tombol Batal difokuskan lebih dulu.
- Angkanya bisa dikosongkan lagi. Konfirmasinya menyebut bahwa produk yang belum
  diatur berhenti dijual.
- Baru bisa diisi setelah akun SBI pusat ada. Mengganti akun SBI tidak menghapusnya.

### Harga

| Produk | Pelanggan membayar |
|---|---|
| Pulsa, paket data, token PLN | harga usaha + untung bawaan |
| Tagihan | tagihan menurut harga usaha + untung bawaan × jumlah bulan |

Tidak ada pembulatan tambahan. Potongan saldo usaha, untung pengelola, dan aturan
komisi tidak berubah.

### Admin usaha: Produk layanan

```text
Produk yang belum Anda atur dijual dengan untung bawaan Rp 1.000 dari
pengelola Zahlungs. Anda bisa mengubahnya kapan saja.

INDOSAT NASIONAL 5.000                              Rp 7.025
Harga usaha Rp 6.025 · Untung Rp 1.000 (bawaan)
                                [Berhenti jual] [Ubah untung]
```

- **Ubah untung** menjadikannya pilihan admin; sejak itu tidak ikut angka bawaan,
  walaupun nilainya sama. Popup-nya dimulai dari angka bawaan.
- **Berhenti jual** juga bisa untuk produk yang belum diatur, dan tetap berhenti
  walaupun angka bawaan atau harga pusat berubah.
- **Kembalikan ke bawaan** untuk produk yang dicentang: untungnya mengikuti angka
  bawaan lagi, status dijualnya tetap. Tanpa ini, usaha yang sudah menekan "Pilih
  semua > Atur untung" tidak akan pernah bisa ikut angka bawaan. Tombolnya hanya ada
  selama angka bawaan terisi.
- Export Excel memuat produk bawaan juga, dengan jenis margin "Rupiah (bawaan)".

### Kasir

Tidak ada layar baru; produknya hanya bertambah. Untung tidak ditampilkan. Bila
harga berubah saat layar terbuka, penjualannya ditolak dengan pesan harga berubah,
seperti sekarang.

### Usaha dengan akun deposit sendiri

Tidak berubah: produk yang belum diatur tidak dijual. Usaha yang dikembalikan dari
layanan pusat ke akun sendiri hanya menjual produk yang diatur adminnya; produk
bawaannya tampil lagi sebagai "Belum diatur".

### Data dan letak kode

- `central_service_accounts.default_margin` (desimal, kosong = belum diisi), sebaris
  dengan batas saldo SBI.
- `service_products.default_margin` (boolean, bawaan `false`): baris yang mengikuti
  angka bawaan. Semua baris yang ada sekarang adalah pilihan admin, jadi tetap `false`.
- Baris bawaan dibuat saat pertama kali dicek tagihannya, dijual, atau dihentikan.
  Dua kasir bersamaan tetap menghasilkan satu baris (indeks unik yang sudah ada).
- `Services.CentralCatalog` tetap satu-satunya tempat aturannya: `list_products/2`,
  `get_sellable/2`, `offers/2`, dan `fill/3`. Produk tanpa baris diberi kunci yang
  menyebut produk pusatnya, supaya tidak tertukar dengan nomor baris; layar kasir
  mengirim kunci itu ke `inquire/4` dan `record/3`.
- Satu migrasi, hanya menambah dua kolom. Harus berhasil **sebelum** restart.
- Teks yang ikut diperbaiki: popup "Pakai layanan pusat" ("Adminnya perlu mengatur
  harga jual dulu"), pengantar Produk layanan, dan layar kasir yang kosong.
- Ikut diperbarui: `CLAUDE.md`, `docs/IA.md`, `docs/DEPLOYMENT.md` (catatan upgrade).

## Yang perlu Anda ketahui

- **Komisi kasir dalam rupiah bisa lebih besar dari untung bawaan.** Misalnya komisi
  Rp 2.000 dengan untung bawaan Rp 1.000: usaha rugi Rp 1.000 per transaksi. Ini
  sudah bisa terjadi sekarang bila untungnya diatur kecil.
- **Mengubah angka bawaan langsung mengubah harga di semua usaha layanan pusat** untuk
  produk yang belum diatur. Adminnya tidak diberi tahu selain lewat halamannya.
- Produk pusat yang sudah pernah dijual atau dihentikan sebuah usaha tidak bisa
  dihapus, hanya dimatikan, seperti sekarang.

## Keadaan yang harus diuji

- Angka belum diisi, Rp 0, dan Rp 1.000, untuk pulsa, paket data, token PLN dengan
  pengecekan pemilik, dan tagihan 1 dan 3 bulan: harga, potongan saldo, dan komisi.
- Usaha baru dipindahkan: semua produk aktif ada di kasir. Produk pusat baru ikut
  muncul; yang dimatikan atau gangguan tidak bisa dijual.
- Pilihan admin tidak berubah saat angka bawaan berubah; dihentikan tetap berhenti;
  kembali ke bawaan mengikuti angka terbaru.
- Angka berubah atau dikosongkan saat layar kasir terbuka, dan di antara cek tagihan
  dan bayar.
- Dua kasir menjual produk bawaan yang sama untuk pertama kalinya bersamaan.
- Pindah ke akun sendiri dan kembali; usaha berakun sendiri tidak berubah sama sekali.
- Admin usaha dan kasir tidak bisa mengubah angka bawaan; admin tidak bisa mengubah
  produk usaha lain; kunci produk karangan ditolak.

## Peluncuran

1. Backup, build, migrasi, restart. Belum ada yang berubah bagi usaha.
2. Superadmin mengisi **Untung bawaan usaha** di Layanan pusat.
3. Usaha yang sudah mengatur semua produknya menekan **Kembalikan ke bawaan** bila
   ingin ikut angka itu.
4. Uji satu penjualan kecil di satu usaha sebelum memindahkan usaha lain.
