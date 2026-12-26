# Unggah foto produk

Tanggal: 2026-12-12 · Branch: `feat/foto-produk` (dari `feat/fnb-kedai-kopi`,
yang belum di-merge: foto dipakai di tile kasir kedai kopi)

## Maksud

Pemilik usaha, terutama kedai kopi yang ditawari Zahlungs, menyiapkan menunya
sendiri. Sekarang foto produk hanya bisa diisi sebagai **link gambar** (isian
"Image URL", `products.image_url`), yang menuntut foto sudah ada di internet
dan link-nya langsung ke file. Itu menyulitkan orang yang memotret menu dengan
HP. Fitur ini membuat mereka bisa **memilih foto dari HP/tablet** di form
produk, dan foto itu tampil di tile menu kasir kedai.

Ukuran berhasil:

- Admin memotret atau memilih foto di form produk, menyimpan, dan foto muncul
  di tile kasir kedai, tanpa langkah lain.
- Foto tetap ada setelah aplikasi di-deploy ulang (bila volume dipasang sesuai
  panduan) dan bisa dipulihkan dari backup.
- Tidak ada file selain JPEG/PNG/WebP yang bisa tersimpan atau tersaji dari
  folder foto.
- Tidak ada dependensi baru.

## Tujuan, bukan tujuan, anti-tujuan

Tujuan: unggah satu foto per produk dari form produk; foto dikecilkan di
browser; disimpan di disk server; foto lama dibersihkan; panduan deploy dan
backup diperbarui.

Bukan tujuan: memotong/mengedit foto, banyak foto per produk, foto di tile
kasir toko atau di halaman lain, penyimpanan cloud (S3/R2), foto untuk produk
layanan (PPOB), migrasi foto link yang sudah ada ke disk.

Anti-tujuan:

- File berbahaya (SVG, HTML, skrip) tersaji dari domain aplikasi.
- Foto hilang diam-diam saat deploy ulang tanpa peringatan di panduan.
- Satu organisasi bisa menghapus atau menimpa foto organisasi lain.
- File yatim menumpuk dari unggahan yang tidak jadi disimpan.

## Pendekatan

Penyimpanan dipilih pemilik produk: **A. disk server aplikasi sendiri**
(bukan B. layanan cloud). Alasan: aplikasi berjalan di satu server, foto
kecil setelah dikecilkan, tanpa akun/biaya/kunci rahasia baru. B lebih tahan
kehilangan data dan menyajikan dari domain lain; ditinggalkan untuk nanti.
Penyimpanan dibuat sebagai satu modul dengan satu pintu (simpan, hapus,
alamat) supaya bisa diganti ke B tanpa mengubah halaman.

Dalam A ada satu cara masuk akal: **unggah bawaan LiveView** (`allow_upload`)
di komponen form produk, ditambah **pengecil foto di browser** (hook JS,
canvas). Controller unggah terpisah atau library pengolah gambar di server
hanya menambah kode/dependensi.

## Yang diputuskan

### 1. Tampilan di form produk

Form produk (`ProductLive.FormComponent`, admin) mengganti isian "Image URL"
dengan bagian "Foto":

```
Foto
┌──────────┐  [ Pilih foto ]  [ Hapus foto ]
│ pratinjau │  JPG, PNG atau WebP. Dikecilkan otomatis.
└──────────┘  atau pakai link gambar: [ https://...        ]
```

- "Pilih foto" membuka kamera/galeri di HP (`accept` gambar).
- Pratinjau: foto yang baru dipilih (sebelum disimpan), atau foto/link yang
  tersimpan; tanpa foto, kotak kosong dengan ikon.
- "Hapus foto" mengosongkan foto produk saat disimpan.
- Isian link tetap ada sebagai cadangan, dengan aturan sekarang.
- Kesalahan (jenis salah, terlalu besar) tampil di bawah bagian Foto, dalam
  bahasa Indonesia.

### 2. Alur unggah

1. Browser mengecilkan foto: sisi terpanjang paling besar **800 px**, disimpan
   ulang sebagai **JPEG kualitas 0,85** (umumnya ~100 KB). Gambar yang sudah
   kecil tidak diperbesar.
2. LiveView menerima satu file, **maksimal 1 MB**, ekstensi `.jpg .jpeg .png
   .webp`.
3. Saat **Simpan** (bukan saat dipilih), server membaca isi file dan
   memastikan jenisnya dari **tanda tangan byte** (magic bytes): JPEG
   `FF D8 FF`, PNG `89 50 4E 47 0D 0A 1A 0A`, WebP `RIFF....WEBP`. Lainnya
   ditolak, apa pun nama atau jenis yang dilaporkan browser.
4. File disimpan dengan nama acak buatan server, ekstensi sesuai jenis yang
   terdeteksi, di `<folder foto>/products/<organization_id>/<acak>.<ext>`.
5. `products.image_url` diisi alamatnya, `/uploads/products/<org_id>/<acak>.<ext>`.
   Kasir dan tempat lain yang membaca `image_url` tidak berubah.
6. Bila browser tidak bisa mengecilkan (JS gagal), file asli tetap dikirim dan
   tunduk pada batas 1 MB yang sama.

### 3. Membersihkan

- Foto lama (alamat yang dimulai `/uploads/products/<org_id_produk>/`) dihapus
  dari disk **setelah** perubahan produk tersimpan, saat diganti foto lain,
  diganti link, atau dihapus. Link luar tidak pernah dihapus apa pun.
- Penghapusan hanya untuk nama file berpola yang dibuat server (acak +
  ekstensi yang diizinkan) di folder organisasi produk itu; jalur lain
  (`..`, organisasi lain) diabaikan.
- Unggahan yang dipilih tapi form tidak disimpan tidak meninggalkan file
  (file baru ditulis saat Simpan).
- Produk yang dihapus (soft delete) **tetap** menyimpan fotonya.
- Kegagalan menghapus file dicatat di log, tidak menggagalkan penyimpanan.

### 4. Menyimpan dan menyajikan

- Folder foto diatur lewat konfigurasi `config :zahlungs, :uploads_dir`.
  Prod: variabel lingkungan **`UPLOADS_DIR`** (di `config/runtime.exs`);
  dev: folder `uploads/` di root proyek (masuk `.gitignore`); test: folder
  sementara per jalankan.
- Disajikan di **`/uploads`** oleh `Plug.Static` dari folder itu, hanya
  ekstensi `jpg jpeg png webp`, dengan header `x-content-type-options:
  nosniff`. Tidak ada daftar isi folder.
- Folder dibuat otomatis bila belum ada.

### 5. Panduan deploy (`docs/DEPLOYMENT.md`)

- Docker: contoh `docker run` memasang volume, mis.
  `-v /srv/zahlungs/uploads:/app/uploads -e UPLOADS_DIR=/app/uploads`.
- Bare metal: folder tetap di luar folder rilis.
- Backup terjadwal mencakup folder foto, di samping database.
- Peringatan: tanpa volume, foto hilang saat container diganti.

### 6. Keputusan tambahan (usulan penulis, setelah pemeriksaan pembangun)

1. **Semua produk** punya bagian Foto, Barang maupun Menu, seperti isian link
   sekarang. Foto hanya tampil di tempat yang sudah membaca `image_url` (tile
   kasir kedai); tidak ada tempat tampil baru.
2. **Jenis produk atau jenis usaha berubah:** foto dibiarkan.
3. **Urutan saat Simpan:** tulis file baru → simpan produk → bila simpan gagal,
   file baru dihapus lagi; bila berhasil, file lama dihapus. Jadi kegagalan
   tidak meninggalkan file yatim, dan foto lama hilang hanya setelah yang baru
   tersimpan.
4. **Isian link hanya menerima link `http://` atau `https://`** (atau kosong).
   Alamat `/uploads/...` hanya bisa diisi oleh server lewat unggahan, tidak
   pernah diketik, supaya satu organisasi tidak bisa menunjuk foto organisasi
   lain. Form mengirim link di field sendiri; server yang menentukan
   `image_url`: unggahan baru → alamatnya; "Hapus foto" → kosong; link diisi →
   link itu; selain itu → nilai lama tetap. Saat produk punya foto unggahan,
   isian link tampil kosong.
5. **Batas ukuran dan proxy:** unggahan LiveView lewat websocket dalam potongan
   kecil, jadi batas body proxy (nginx) tidak berlaku; panduan deploy tidak
   perlu mengubahnya.
6. **Foto bersifat publik** (tanpa login), disajikan sebelum plug sesi/login,
   karena alamatnya acak dan isinya foto menu. Folder `uploads/` dev masuk
   `.gitignore` dan `.dockerignore`.
7. **Tanpa migrasi:** link yang sudah ada tetap berlaku dan tidak dipindahkan.

## Batasan

- LiveView/controller hanya memanggil context; logika simpan/hapus/cek jenis
  di modul penyimpanan + `Catalog`.
- Multi-tenant: folder per `organization_id` produk; tidak pernah dari params.
- Unggah hanya di form produk (admin), dicek seperti form sekarang.
- Tes tidak menulis ke folder dev; memakai folder sementara.
- Teks layar bahasa Indonesia; kode, komentar, commit bahasa Inggris.
- Dev DB berisi data nyata: contoh di kode, tes dan dokumen dibuat-buat.

## Diserahkan ke pembangun

- Nama modul penyimpanan dan fungsinya (simpan, hapus, alamat), dan apakah
  pengecekan magic bytes ada di modul itu.
- Bentuk persis hook JS (nama, cara memanggil unggah LiveView setelah
  dikecilkan), selama tidak menambah dependensi.
- Cara `Plug.Static` membaca folder yang diatur saat runtime.
- Panjang/alfabet nama acak (cukup tak tertebak, mis. 16 byte base32/hex).
- Tampilan persis pratinjau dan pesan kesalahan.
