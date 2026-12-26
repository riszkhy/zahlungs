# Layar panggilan pelanggan (kedai kopi, tahap 4) — desain

Tanggal: 2026-12-26 · Status: disetujui 2026-12-26 · Branch `feat/layar-panggilan`

## Latar belakang

Setiap pesanan kedai sudah punya nomor antrean di struk, dan tombol **Selesai** di
layar barista sudah mencatat kapan minumannya jadi. Pelanggan belum bisa
melihatnya: mereka menunggu dipanggil atau bolak-balik bertanya.

## Tujuan

1. Pelanggan melihat nomornya sedang dibuat atau sudah siap diambil, dari TV atau
   tablet di kedai, atau dari HP-nya sendiri.
2. Barista tidak mendapat ketukan tambahan.

Di luar cakupan: suara yang menyebut nomor, tombol "panggil lagi", tahap
"diambil", mencari "nomor saya" di HP, iklan atau gambar di layar, menjaga layar
tetap menyala (diatur di perangkat), dan toko ritel.

Yang tidak boleh terjadi:

- Nama pelanggan, isi pesanan, harga, atau id dari database terlihat di layar.
- Dari layar ini orang bisa masuk ke bagian lain aplikasi.
- Nomor cabang atau organisasi lain ikut tampil.
- Nomor lama disangka terbaru saat sambungan putus.
- Penjualan atau layar barista terganggu karena layar ini.

## Pendekatan

- **A. Link khusus tanpa login** ← dipilih pemilik produk (2026-12-26). Layar yang
  menghadap orang luar tidak menyimpan akun apa pun, dan linknya bisa dibuka
  pelanggan. Perlu satu kolom baru.
- B. Halaman dengan login kasir: tanpa perubahan database, tetapi siapa pun yang
  memegang perangkatnya bisa membuka riwayat penjualan dan piutang.

## Yang diputuskan pemilik produk

1. Dua bagian: "Sedang dibuat" dan "Siap diambil". Nomor pindah saat barista
   menekan Selesai, dan kembali bila ditekan Kembalikan.
2. Nomor siap hilang sendiri setelah 10 menit.
3. Pesanan yang batal atau diretur langsung hilang.
4. Hanya nomor antrean dan nomor meja yang tampil.
5. Nomor yang baru siap menonjol dan berbunyi.
6. Admin membuat link per cabang dan bisa menggantinya; link lama langsung mati.

## Rancangan

### Data

Satu migrasi: `stores.screen_token`, teks, boleh kosong, unik di semua organisasi.
Tidak pernah diisi dari formulir cabang. Kosong berarti cabang itu belum punya
layar panggilan.

Isinya 10 huruf kecil dan angka acak tanpa yang mirip (tanpa 0/o, 1/l/i), karena
link ini mungkin diketik dengan remote TV. Kemungkinannya ratusan triliun, jadi
tidak bisa ditebak. Huruf besar yang terketik tetap diterima.

### Halaman publik `/q/:token`

- Tanpa login, tanpa bilah atas dan menu Zahlungs. Isinya nama cabang, dua bagian
  tadi, dan tidak ada tautan ke halaman lain.
- **Siap diambil:** paling baru di depan dan paling besar, paling banyak 8 nomor,
  selama 10 menit sejak Selesai; selebihnya tertulis "+N lagi".
- **Sedang dibuat:** paling lama di depan, paling banyak 20 nomor; selebihnya
  tertulis "+N lagi". Seperti layar barista, hanya pesanan 12 jam terakhir.
- Pesanan dari meja menampilkan "Meja N" di bawah nomornya.
- Tanpa pesanan: "Belum ada pesanan."
- **Langsung berubah** lewat siaran yang sudah dipakai layar barista
  (`"barista:store:<id>"`), dan dimuat ulang tiap 30 detik supaya nomor yang sudah
  10 menit pergi.
- **Bunyi** saat ada nomor baru di "Siap diambil", tidak saat halaman dibuka.
  Memakai tombol "Nyalakan suara" yang sama dengan layar barista: peramban menahan
  bunyi sampai layar disentuh sekali.
- **Sambungan putus:** tampil "Terputus, menyambung lagi…".
- **Link tidak berlaku** (salah, sudah diganti, cabang nonaktif, atau cabang bukan
  kedai kopi): "Link layar ini tidak berlaku. Minta link baru ke admin kedai."
  Berlaku juga untuk layar yang sedang terbuka: diganti di pengaturan, langsung mati.
- Terbaca dari jauh di TV, dan tetap rapi di HP (dua bagian bersusun, siap diambil
  di atas).
- Di layar lebar ada QR kecil di pojok, "Pantau dari HP", berisi link yang sama.
- Mesin pencari diminta tidak mendata halaman ini.

### Halaman admin `/admin/stores/:id/screen`

Dibuka dari halaman Toko, di sebelah tombol meja, hanya untuk cabang kedai kopi.

- Belum ada link: penjelasan singkat dan tombol **Buat link**.
- Sudah ada: link dengan tombol salin dan buka di tab baru, serta QR-nya untuk
  dipindai tablet.
- **Ganti link** menanyakan dulu: "Layar dan HP yang memakai link lama langsung
  berhenti."
- Ada keterangan bahwa layar ini mengikuti tombol Selesai di layar barista: tanpa
  itu, semua nomor tetap di "Sedang dibuat".

### Letak kode

- `Zahlungs.QueueScreen`: `new_link(admin, store_id)` (peran dan organisasi dari
  database), `get_store(token)` (lintas organisasi, karena yang membuka adalah
  pelanggan; cabang aktif dan kedai kopi), `board(store, now)` → nomor yang dibuat
  dan yang siap, hanya kolom yang ditampilkan.
- `ZahlungsWeb.QueueScreenLive` (publik, sesi LiveView dan tata letak sendiri) dan
  `ZahlungsWeb.StoreLive.Screen` (admin). Pembuat link dan QR dipakai bersama
  dengan QR meja (`ZahlungsWeb.TableQr`).
- Halaman publik memeriksa ulang linknya setiap kali memuat. Penggantian link
  menyiarkan perubahan, jadi layar yang terbuka langsung tahu.
- `Zahlungs.Barista`, `Sales`, dan layar barista tidak berubah perilakunya.

## Yang saya tentukan sendiri

- Alamat pendek `/q/` dan kode 10 huruf, supaya bisa diketik di TV.
- Batas 8 nomor siap dan 20 nomor dibuat.
- QR "Pantau dari HP" di pojok layar, supaya tidak perlu mencetak apa pun.
- Belum ada tombol "matikan link": mengganti link tanpa membagikannya sudah sama.

## Keadaan yang harus diuji

- Selesai, Kembalikan, batal, dan retur, masing-masing sebelum dan sesudah siap.
- Tepat sebelum dan sesudah 10 menit; lebih dari 8 siap dan lebih dari 20 dibuat.
- Halaman tidak memuat nama pelanggan, nama menu, harga, atau id pesanan.
- Link cabang lain, organisasi lain, cabang nonaktif, cabang ritel, kosong, dan
  asal ketik; huruf besar tetap diterima.
- Link diganti saat layar terbuka: layar itu berhenti menampilkan nomor.
- Kasir dan admin organisasi lain tidak bisa membuat atau mengganti link.
- Admin organisasi lain yang sedang login membuka link: yang tampil tetap cabang
  pemilik link.
- Bunyi: nomor baru siap berbunyi, halaman baru dibuka tidak, nomor yang siap saat
  sambungan putus berbunyi sekali setelah tersambung.

## Peluncuran

Satu migrasi (satu kolom baru yang kosong di `stores`). Tidak ada yang berubah
untuk siapa pun sampai admin kedai menekan Buat link. TV pintar lama mungkin tidak
sanggup membuka halamannya; tablet, stik Android TV, atau layar kedua komputer aman.
