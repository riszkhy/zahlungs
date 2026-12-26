# Gambar di object storage (S3) — desain

Tanggal: 2026-12-24 · Status: rancangan disetujui 2026-12-24 · Branch `feat/penyimpanan-s3`

## Latar belakang

Foto produk dan bukti transfer hanya ada di disk server. Bila server rusak atau
diganti, keduanya hilang kecuali foldernya ikut di-backup. Pengelola ingin
menyimpannya di object storage IDCloudHost, yang mendukung S3.

## Tujuan

1. Gambar baru tersimpan di S3, dan tetap ada walau server diganti.
2. Bukti transfer tetap rahasia: hanya admin usaha itu dan superadmin.
3. Halaman kasir tetap cepat, dan foto yang pernah dibuka tetap tampil saat S3
   terganggu.
4. Gambar lama bisa disalin ke S3 tanpa mematikan aplikasi.

Di luar cakupan: CDN, bucket publik, mengecilkan ulang gambar, membersihkan
salinan di disk, backup database, dan menyimpan file selain dua jenis ini.

Yang tidak boleh terjadi: data menunjuk ke gambar yang tidak pernah tersimpan,
bukti transfer bisa dibuka tanpa login, atau kunci S3 masuk log.

## Pendekatan

- **A. Bucket privat, gambar lewat aplikasi, disk sebagai salinan (dipilih).**
  Alamat gambar dan pemeriksaan hak akses tidak berubah. Lalu lintas gambar
  tetap lewat server, dan gambar yang sudah pernah dibuka tidak diambil lagi.
- B. Foto produk langsung dari bucket publik. Server lebih ringan, tetapi alamat
  di database berubah dan bukti transfer harus dipisah.
- C. Menyalin folder ke S3 secara berkala (rclone). Tanpa perubahan aplikasi,
  tetapi unggahan sejak salinan terakhir bisa hilang.

Tanda tangan permintaan (AWS Signature V4) dibuat sendiri dengan pustaka bawaan
Erlang, seperti klien SBI. Tidak ada dependensi baru.

## Cara kerja

Satu modul, `Zahlungs.Uploads`, menjadi satu-satunya pintu ke file. Kuncinya sama
dengan susunan folder sekarang: `products/<usaha>/<nama>` dan
`topup_proofs/<usaha>/<nama>`.

| | Tanpa S3 | Dengan S3 |
|---|---|---|
| Simpan | tulis ke disk | unggah ke S3, lalu tulis salinan ke disk |
| Buka | baca disk | baca disk; bila tidak ada, ambil dari S3 dan simpan salinannya |
| Hapus | hapus dari disk | hapus dari keduanya |

- **Simpan gagal di S3:** produk atau pengajuan tidak disimpan. Pesannya "Foto
  belum bisa disimpan. Coba lagi." dan yang diketik tetap ada.
- **Salinan di disk gagal ditulis** setelah S3 berhasil: tetap dianggap
  tersimpan, dan dicatat di log.
- **Hapus gagal di S3:** dicatat di log; penyimpanan produk tidak ikut gagal.
- **Foto produk yang tidak ada di disk** hanya dicari ke S3 bila alamatnya
  dipakai sebuah produk, supaya alamat karangan tidak memicu permintaan ke S3.
- **S3 tidak menjawab** saat membuka: 503 tanpa disimpan di cache browser.
- **Bukti transfer** diunggah sebelum transaksi database, supaya baris usaha
  tidak terkunci selama unggahan. Bila pengajuannya batal, buktinya dihapus lagi.
- Salinan ditulis ke nama sementara lalu diganti namanya, jadi file setengah
  jadi tidak pernah disajikan.

Isi folder disk boleh dikosongkan kapan saja setelah semua gambar ada di S3.

## Pengaturan (env server)

| Variabel | Isi |
|---|---|
| `S3_ENDPOINT` | alamat `https://` dari panel penyedia, tanpa nama bucket |
| `S3_BUCKET` | nama bucket privat |
| `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY` | kunci dari panel |
| `S3_REGION` | opsional, bawaan `us-east-1` |

- Tanpa satu pun variabel ini, aplikasi memakai disk seperti sekarang.
- Bila hanya sebagian yang diisi, aplikasi menolak menyala dan menyebut nama
  variabel yang kurang, tanpa menampilkan isinya.
- Endpoint selain `https://` ditolak.
- Alamat file memakai bentuk `<endpoint>/<bucket>/<kunci>`.

Endpoint, region, dan bentuk alamat IDCloudHost belum terkonfirmasi dari
dokumentasi publik. Itu dipastikan dengan perintah periksa di bawah.

## Perintah di server

- **Periksa**, `Release.check_uploads`: menulis, membaca, dan menghapus satu file
  kecil di bucket, lalu menyebut hasil tiap langkah. Bila gagal, kode kesalahan
  dari penyedia ditampilkan (misalnya `SignatureDoesNotMatch`). Perintah ini juga
  membuka file itu tanpa kunci: bila berhasil, bucketnya publik dan perintah
  gagal dengan peringatan.
- **Salin gambar lama**, `Release.copy_uploads`: menjalankan pemeriksaan di atas,
  lalu mengunggah gambar di disk yang belum ada di S3 dengan ukuran sama. Bisa
  diulang, tidak menghapus apa pun di disk, dan menyebut jumlah yang disalin,
  dilewati, dan gagal.

Urutan di server: isi env, jalankan periksa, nyalakan ulang aplikasi, lalu salin.
Gambar lama tetap tampil dari disk selama itu. Setelah S3 dipakai, mematikannya
lagi berarti gambar yang tidak ada di disk server itu tidak tampil.

## Uji

Tanda tangan diuji dengan dua contoh resmi AWS. Unggah, buka, dan hapus diuji
dengan S3 tiruan, dan kliennya dengan server HTTP lokal. Tes tidak menghubungi
penyedia. Uji pertama ke IDCloudHost dilakukan pemilik dengan perintah periksa.
