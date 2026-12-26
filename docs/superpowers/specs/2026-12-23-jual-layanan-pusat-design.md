# Menjual lewat layanan pusat (tahap 3a layanan terpusat) — desain

Tanggal: 2026-12-23 · Status: disetujui 2026-12-23 · Branch `feat/jual-layanan-pusat`

## Latar belakang

Saldo usaha (tahap 1) dan akun serta produk pusat (tahap 2) sudah ada, tetapi
belum dipakai menjual. Tahap 3 menyambungkannya, dalam dua bagian:

- **3a (spec ini):** saklar per usaha, harga jual, penjualan, potong dan
  kembalikan saldo.
- **3b:** koreksi, tinjauan, penyelesaian manual, dan rekonsiliasi SBI layanan
  pusat di halaman pengelola.

Sampai 3b selesai, layanan pusat yang jawabannya bertentangan atau menggantung
belum bisa diputuskan dari layar. **Saklar baru dinyalakan untuk usaha sungguhan
setelah 3b.**

## Tujuan

1. Pengelola memindahkan satu usaha ke layanan pusat, dan bisa mengembalikannya.
2. Admin usaha menentukan harga jual tiap produk pusat.
3. Setiap layanan memotong saldo usaha tepat sekali, ditolak bila kurang, dan
   dikembalikan tepat sekali bila gagal.
4. Usaha yang belum pindah tidak merasakan perubahan apa pun.

Di luar cakupan: isi 3b, peringatan saldo menipis dan laporan keuntungan
pengelola (tahap 4), serta penghapusan akun deposit milik usaha.

## Yang dilihat tiap peran

### Pengelola

Di `/platform/balances/:id`: "Layanan: akun sendiri" atau "Layanan pusat",
dengan tombol **Pakai layanan pusat** / **Kembali ke akun sendiri** dan popup
konfirmasi yang menyebut nama usaha dan akibatnya. Saklar ditolak bila akun SBI
pusat belum diisi. Pergantian dicatat: siapa dan kapan.

### Admin usaha

- `/admin/services` pada usaha yang pindah menampilkan produk pusat yang aktif:

  ```
  Pulsa Contoh 10.000   Harga usaha 10.400   Untung 1.600   Harga jual 12.000   Dijual
  Token Contoh 20.000   Harga usaha 20.500   -              Belum diatur
  ```
- Untung diisi per produk: rupiah atau persen, dengan pembulatan harga jual.
  Untuk tagihan: biaya usaha per bulan (rupiah). Beberapa produk bisa dicentang
  lalu diberi untung yang sama.
- Produk yang belum diatur tidak muncul di kasir. Produk bisa berhenti dijual
  tanpa menghapus untungnya.
- Nama, kode, dan harga usaha tidak bisa diubah usaha. **Modal SBI dan untung
  pengelola tidak pernah terlihat.**
- Produk dan akun deposit lama disimpan dan muncul lagi bila usaha kembali ke
  akun sendiri.
- `/admin/service-balance`: mutasi baru "Layanan" (potongan) dan "Layanan gagal"
  (kembali), dengan kode transaksi dan nama produk.

### Kasir

Layar Layanan sama seperti sekarang, cukup dengan produk pusat yang dijual
usahanya. Bila saldo kurang: **"Saldo tidak cukup, hubungi admin."**, tanpa
menyebut jumlah, dan layanan tidak tercatat.

## Harga

| | Pulsa, paket data, token | Tagihan |
|---|---|---|
| Harga usaha | modal + untung pengelola, dibulatkan | total SBI + biaya pengelola × bulan, dibulatkan |
| Harga jual | harga usaha + untung usaha, dibulatkan | harga usaha + biaya usaha × bulan, dibulatkan |

- Yang disimpan adalah untung usaha, bukan harga jualnya. Harga usaha naik,
  harga jual ikut naik, sehingga tidak pernah di bawah harga usaha.
- Harga jual yang dilihat kasir dicek lagi saat dicatat; bila sudah berubah,
  layanan ditolak dan harga baru ditampilkan, seperti sekarang.
- Pada transaksi, "modal" usaha = harga usaha. Laporan layanan dan komisi kasir
  usaha karena itu benar tanpa diubah. Modal SBI disimpan terpisah, hanya untuk
  pengelola.

## Aturan saldo

1. Pencatatan layanan dan potongan saldo terjadi dalam satu transaksi database:
   dua-duanya jadi, atau tidak sama sekali. Permintaan ke SBI baru dikirim
   sesudahnya.
2. Saldo usaha dikunci saat dipotong, jadi dua kasir bersamaan tidak bisa
   memakai saldo yang sama. Saldo tepat sama dengan harga usaha: boleh.
3. Yang dipotong adalah harga usaha saat dicatat. Bila SBI ternyata mengambil
   lebih atau kurang, saldo usaha tidak berubah; selisihnya milik pengelola.
4. Status menjadi gagal: saldo kembali penuh, langsung, bersamaan dengan
   perubahan statusnya. Uang pelanggan tetap dikembalikan kasir lewat "Perlu
   dikembalikan", seperti sekarang.
5. Status yang masih diproses tetap terpotong. Waktu habis atau jaringan putus
   berarti masih diproses, tidak pernah dianggap gagal.
6. Jawaban ganda, telat, atau bersamaan tidak memotong atau mengembalikan dua
   kali: transaksinya dikunci dan menyimpan tanda apakah sedang terpotong.
7. Mutasi tidak pernah diubah atau dihapus. Jumlah mutasi satu transaksi selalu
   sama dengan harga usahanya atau nol.

## Aturan lain

- Sumber layanan ditentukan saat dicatat dan melekat pada transaksi. Setelah
  usaha pindah ke arah mana pun, layanan yang masih diproses tetap diselesaikan
  lewat akun yang mengirimnya, dan saldonya mengikuti sumber itu.
- Hasil cek tagihan dari sumber lama tidak berlaku setelah pindah: kasir
  diminta mengecek lagi.
- Usaha yang pindah tidak perlu memilih akun deposit di toko; Beranda dan menu
  layanan mengikuti.
- Produk pusat yang nonaktif, atau yang menurut SBI terganggu, kosong, atau
  tidak ditemukan, tidak bisa dijual.
- Produk pusat yang sudah diatur harganya oleh usaha tidak bisa dihapus, hanya
  dinonaktifkan.
- Pesan asli SBI bisa memuat harga atau saldo akun pusat. Untuk layanan pusat,
  usaha melihat pesan umum ("Gagal di penyedia", "Belum ada jawaban
  penyedia"); pesan aslinya hanya untuk pengelola.
- Admin usaha tidak bisa mengoreksi, meninjau, menandai manual, atau
  merekonsiliasi layanan pusat. Pesannya: "Hubungi pengelola Zahlungs."
- Peran, usaha, dan sumbernya dibaca dari database, bukan dari halaman.

## Pilihan yang dipertimbangkan

| Pilihan | Kelebihan | Kekurangan |
|---|---|---|
| **A. Jalur yang ada, ditambah sumber "pusat"** (dipilih 2026-12-23) | Shift, struk, komisi, laporan, dan cek status ikut bekerja | Kode yang sedang dipakai berubah; tes lama harus tetap lulus |
| B. Jalur terpisah | Kode lama utuh | Aturan uang ditulis dua kali |
| C. Semua usaha pindah sekaligus | Kode lama bisa dihapus | Satu masalah mengenai semua usaha |

## Rancangan teknis

### Data

- `organizations.service_source`: `"own"` (bawaan) | `"central"`, ditambah siapa
  dan kapan terakhir diganti.
- `service_products.central_product_id` (boleh kosong, unik per organisasi):
  baris penghubung yang hanya menyimpan untung, pembulatan, dan status dijual.
  Isi lainnya dibaca dari produk pusat setiap kali dipakai, tidak disalin.
- `service_transactions`: `source`, `provider_cost` (modal SBI),
  `wallet_charged`; `deposit_account_id` kosong untuk layanan pusat. Sama untuk
  `service_inquiries.source`.
- `service_wallet_entries`: jenis `service` dan `service_return`, dengan
  `service_transaction_id`.

### Modul

- Satu fungsi menentukan akun penyedia sebuah transaksi (akun deposit atau akun
  pusat); pengiriman, cek status, dan callback memakainya.
- Satu fungsi di `ServiceWallets` menyesuaikan potongan dengan status transaksi,
  dipanggil di setiap tempat status dicatat atau berubah, di dalam transaksi
  database yang sama.
- Urutan kunci: shift, transaksi, lalu saldo usaha paling akhir, supaya tidak
  saling menunggu.

### Tes

- Semua tes layanan yang ada tetap lulus tanpa diubah.
- Saldo: cukup, pas, kurang; gagal; jawaban ganda dan telat; pindah sumber saat
  masih diproses; jumlah mutasi cocok dengan saldo.
- **Bersamaan, dengan koneksi database sungguhan** di database tes: dua kasir
  berebut saldo yang cukup untuk satu; dua jawaban gagal sekaligus; isi saldo
  bersamaan dengan penjualan.
- Kerahasiaan: modal SBI, untung pengelola, dan pesan asli SBI tidak muncul di
  halaman, struk, atau ekspor usaha.
- Tes tidak pernah memanggil SBI.
