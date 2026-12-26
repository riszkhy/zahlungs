# Saldo usaha (tahap 1 layanan terpusat) — desain

Tanggal: 2026-12-22 · Status: disetujui 2026-12-22 · Branch `feat/saldo-usaha`

## Latar belakang

Pengelola platform (superadmin) akan memegang satu akun SBI dan satu daftar
produk layanan untuk semua usaha. Usaha membayar di muka: transfer ke
pengelola, saldonya ditambah, dan setiap layanan memotong saldo itu.

Programnya empat tahap, masing-masing dengan spec sendiri:

1. **Saldo usaha** (spec ini): buku saldo per usaha.
2. Produk dan akun SBI pusat, di halaman superadmin.
3. Penjualan layanan pindah ke pusat: potong saldo, tolak bila kurang,
   kembalikan bila gagal.
4. Pengajuan isi ulang dengan bukti transfer, peringatan saldo menipis,
   laporan keuntungan pengelola.

Yang sudah disepakati untuk seluruh program: saldo di muka; katalog pusat;
tiga harga (modal SBI, harga usaha dari pengelola, harga jual dari admin
usaha); selisih modal SBI ditanggung pengelola; jumlah saldo hanya dilihat
admin usaha dan pengelola.

## Tujuan tahap 1

1. Superadmin bisa menambah saldo sebuah usaha dan mengoreksinya.
2. Saldo dan mutasinya selalu cocok, dan setiap perubahan tercatat: siapa,
   kapan, berapa, dan alasannya.
3. Admin usaha bisa melihat saldo dan mutasinya sendiri.

Di luar cakupan: memotong saldo untuk layanan (tahap 3), pengajuan isi ulang
dan unggah bukti (tahap 4), penarikan saldo sebagai fitur tersendiri.
**Penjualan layanan tidak berubah sama sekali di tahap ini**; akun deposit
milik usaha tetap berjalan.

## Yang dilihat superadmin

Menu baru **Saldo usaha** (`/platform/balances`): usaha beserta saldonya,
urut nama, dengan pencarian nama. Yang tampil: usaha aktif, ditambah usaha
berstatus lain yang sudah punya mutasi.

```
Saldo usaha                         [Cari usaha...]
┌──────────────────────────────────────────────┐
│ Toko Contoh          Aktif      Rp 1.250.000 │
│ Kedai Contoh         Aktif              Rp 0 │
│ Kedai Baru           Ditangguhkan  Rp 40.000 │
└──────────────────────────────────────────────┘
```

Halaman satu usaha (`/platform/balances/:id`):

```
← Saldo usaha
Toko Contoh
Rp 1.250.000        [Tambah saldo]  [Koreksi]

Mutasi
22 Des 2026 10:15  Tambah saldo   +1.000.000   1.250.000
                   transfer Bank Contoh · oleh pengelola@contoh.test
20 Des 2026 09:02  Koreksi          -50.000     250.000
                   salah ketik isi ulang · oleh pengelola@contoh.test
```

- **Tambah saldo**: jumlah dan catatan (opsional).
- **Koreksi**: pilih Tambah atau Kurangi, jumlah, dan alasan (wajib).
- Keduanya memakai popup dua langkah: isi, lalu konfirmasi yang menyebut nama
  usaha, jumlah, serta saldo sebelum dan sesudah. Konfirmasi hanya berlaku
  selama popup terbuka, jadi klik kedua tidak mencatat dua kali.
- Mutasi terbaru di atas, 25 per halaman.

## Yang dilihat admin usaha

Halaman **Saldo layanan** (`/admin/service-balance`), hanya baca: saldo dan
mutasi, tanpa nama pencatat (cukup "Pengelola Zahlungs"). Bila belum ada
mutasi: "Belum ada saldo."

Di tahap ini halamannya dicapai lewat tautan di `/admin/deposits`, bukan menu
utama, dan memuat catatan: "Saldo ini belum dipakai untuk layanan. Layanan
masih memotong akun deposit Anda sendiri." Menu utama dan penghapusan catatan
itu masuk tahap 3.

Kasir tidak bisa membuka halaman ini (aturan admin yang sudah ada).

## Aturan

- Jumlah berupa rupiah bulat, 1 sampai 1.000.000.000 per mutasi. Input uang
  membaca "150.000" sebagai seratus lima puluh ribu, seperti form lain.
- Tambah saldo hanya untuk usaha **aktif**. Koreksi boleh untuk status apa
  pun, supaya sisa saldo usaha yang ditangguhkan bisa dibereskan.
- Koreksi **boleh membuat saldo minus**. Contoh: isi ulang salah ketik dan
  sudah terpakai sebagian; minus berarti usaha itu berutang. Popup memberi
  peringatan. Penjualan (tahap 3) tidak pernah boleh membuatnya minus.
- Mutasi tidak bisa diubah atau dihapus. Kesalahan dibetulkan dengan koreksi.
- Catatan paling panjang 255 karakter, spasi tepi dibuang.
- Hanya superadmin yang boleh menulis; perannya dibaca dari database, bukan
  dari sesi.

## Cara membangun

| Cara | Untung | Rugi |
| --- | --- | --- |
| **A. Buku mutasi + saldo tersimpan** (dipilih) | Cek saldo di tahap 3 cukup mengunci satu baris; mutasi menjelaskan setiap angka | Dua tempat harus selalu diubah bersama |
| B. Saldo dihitung dari mutasi setiap kali | Tidak bisa berselisih | Makin lambat, dan tetap butuh kunci supaya dua penjualan tidak lolos bersamaan |
| C. Pakai `deposit_accounts` yang ada | Tanpa tabel baru | Saldonya perkiraan, tanpa penolakan; mencampur deposit usaha dengan saldo di pengelola |

### Tabel

`service_wallets`, satu baris per usaha:

- `organization_id` (unik, wajib), `balance` decimal(15,2) default 0.

`service_wallet_entries`:

- `organization_id`, `kind` (`topup` | `correction`; tahap 3 menambah jenis
  untuk layanan), `amount` decimal(15,2) bertanda, `balance_after`
  decimal(15,2), `note`, `recorded_by_id`, waktu.
- Indeks `(organization_id, id)`.

Saldo punya tabel sendiri, bukan kolom di `organizations`: baris itu akan
dikunci pada setiap penjualan layanan, sedangkan baris `organizations` ikut
terkunci oleh setiap penulisan yang merujuk ke sana.

Keduanya punya `organization_id`, jadi dijaga pemisah data `Zahlungs.Repo`.
Fungsi superadmin memakai `skip_org_id: true` dengan id usaha yang eksplisit.

### Modul `Zahlungs.ServiceWallets`

- `balance(organization_id)`: saldo, 0 bila belum ada baris.
- `list_entries(organization_id, limit:, offset:)` dan `count_entries/1`.
- `list_wallets(superadmin, search:)`: usaha dan saldonya, satu query.
- `top_up(superadmin, organization_id, attrs)`
- `correct(superadmin, organization_id, attrs)`
- `subscribe(organization_id)`: pesan `{:service_wallet_changed, id}` setelah
  transaksi berhasil, supaya halaman yang terbuka ikut berubah.

Galat: `:not_platform_admin`, `:not_found`, `:not_active` (tambah saldo saja),
atau changeset.

Semua perubahan lewat satu fungsi dalam satu transaksi: buat baris saldo bila
belum ada, kunci (`FOR UPDATE`), hitung saldo baru, tulis mutasi dengan
`balance_after`, simpan saldo. Tahap 3 memakai fungsi yang sama.

Halaman admin mengambil usaha dari scope, tidak pernah dari parameter.

## Pengujian

- Tambah saldo dan koreksi: saldo, `balance_after`, dan jumlah semua mutasi
  selalu sama.
- Ditolak: 0, minus, pecahan, di atas batas, koreksi tanpa alasan, tambah
  saldo untuk usaha tidak aktif, usaha yang tidak ada.
- Admin usaha dan kasir tidak bisa menulis, juga bila sesi mereka mengaku
  superadmin.
- Koreksi sampai minus diterima.
- Admin usaha A tidak melihat saldo atau mutasi usaha B.
- Akses halaman: superadmin, admin, kasir, tamu.
- Popup: konfirmasi kedua tidak mencatat apa pun; id angka maupun teks
  diterima.

## Dampak

- Satu migrasi, dua tabel baru, tanpa mengubah tabel lama. Database tes
  mungkin masih sama dengan database dev, jadi migrasinya bisa ikut berjalan
  di dev saat tes dijalankan; kedua tabel mulai kosong.
- Tanpa dependency baru.
- Dokumen: `CLAUDE.md`, `docs/IA.md`, `docs/SAAS-multi-pemilik.md`.
