# Barber Empire — v3.3.0, native-client Auto Cut

Target: **Barber Empire**, PlaceId **129516203408961**.

## Status dan alasan perubahan

**Belum diverifikasi di client/server Roblox.** Sandbox pengembangan tidak menjalankan Roblox atau executor. Tes lokal di bawah bukan bukti Auto Cut sudah bekerja di perangkat pengguna atau menghasilkan lima bintang.

Laporan pengguna berlaku untuk **file v3.1.0 terbaru**, dengan gejala **“Ga terjadi apa apa.”** Pembaruan ini **tidak** menganggap penyebabnya loader lama.

Ada kelemahan struktural yang terkonfirmasi dari kode v3.1: controller memanggil `NewCustomer → CutStart → PayCut`, tetapi **tidak menjalankan proses pemotongan pada client**. Mengirim angka rating 5 bukan solver rambut, dan fixture tes yang menerima payload itu bukan bukti game menerimanya. Jalur tersebut, receipt rekaan, ledger token, serta penghitung five-star yang bergantung pada schema tidak terverifikasi **sudah dihapus**, bukan dipertahankan sebagai fallback.

v3.2 memakai profil client yang ditemukan pada dua sumber publik terpisah: **`HairLab.Client.CutStation.isActive / autoPerfect / ui`**. API divalidasi pada runtime, solver dipanggil sebelum tombol Done asli, lalu controller mengamati alur ClipTok. Ini memperbaiki kelemahan implementasi tersebut, **tetapi belum membuktikan seluruh penyebab gejala pengguna sudah terisolasi atau beres**. Nama `autoPerfect` sendiri juga bukan bukti hasil lima bintang.

### Audit lanjutan v3.3 setelah v3.2 dikirim

Pengguna meminta dilanjutkan sampai benar-benar berfungsi, bukan berhenti pada ketidakpastian. Audit kode v3.2 menemukan penghalang tambahan: **inisialisasi haircut masih bergantung pada ClipTok serta kapabilitas aktivasi Done**. Jadi CutStation yang valid bisa gagal sebelum solver mendapat kesempatan berjalan. Ini penghalang yang dapat dibuktikan dari implementasi, **belum diagnosis terkonfirmasi dari executor/perangkat pengguna**; belum ada hasil live v3.2 yang diberikan.

Perubahan v3.3:

- **Hanya CutStation yang wajib untuk memotong.** ClipTok dan Finish dimuat independen, masing-masing watchdog 8 detik. ClipTok hilang, salah bentuk, getter error, atau require menggantung tidak lagi menghentikan solver haircut aktif. Modul terlambat muncul/diganti bisa terikat tanpa mengulang solver/Done. Watchdog require yang sudah dimulai tetap dibersihkan saat OFF/mati, tanpa memulai require baru ketika OFF.
- **Kompatibilitas executor diperluas, bukan membuat remote tebakan.** Mendukung `debug.getupvalue` value-only/nama+value, `debug.getupvalues` sparse, dan alias global yang sesuai; nilai `false` tidak hilang. Ini membantu pembacaan Finish/Next maupun callback Done pada executor yang tidak menyediakan semua varian debug.
- **Done punya tiga jalur eksklusif:** satu callback asli yang cocok, event Activated asli, atau satu Return yang dibatasi konteks. Tidak mencoba jalur kedua sesudah pengiriman pertama gagal/hasilnya ambigu. Tidak ada Enter global, klik koordinat, atau spam tombol.
- Jika **tidak ada jalur Done aman**, solver tetap dijalankan, lalu `WAIT_DONE` memberi waktu 25 detik untuk menekan Done asli sendiri. Progres native setelah solver diamati tanpa mengirim Done duplikat. Ini bantuan pemotongan, **bukan klaim full AFK pada executor tanpa kemampuan aktivasi**.
- **Call** juga menerima prompt `Call` tanpa ObjectText hanya di container `Workspace.Customers` yang diamati sumber publik, dengan ownership lokal tetap wajib. Jalur `Town.Plots`/`OwnerId` didukung. Tanpa `fireproximityprompt`, adapter dapat memakai InputHoldBegin/End dan durasi prompt asli yang terbatas.
- Input yang dimiliki script dilepas saat OFF/unload/timeout, kehilangan fokus, chat/menu aktif, karakter mati, atau prompt tidak lagi valid/dekat. Objek Done/Call yang sudah terlepas dari hierarki game tidak dipakai. Handler Done asli tetap milik game, termasuk executor yang menjalankan firesignal secara inline dan yield di Finish.
- UI menampilkan status modul video dan jalur Done terakhir. `WAIT_VIDEO`/`WAIT_POST` membedakan rambut yang sudah diproses dari modul video/post yang belum tersedia; tidak lagi menyamarkannya sebagai kegagalan solver atau mengulang haircut.

Tes baru sengaja memvariasikan profil publik dan menangkap kegagalan cleanup/yield/watchdog sebelum perbaikan. Semua itu masih **mock**, bukan capture atau eksekusi client Roblox.

| Kriteria | Status pembaruan ini |
| --- | --- |
| Satu toggle Auto Cut | Diimplementasikan; tidak membutuhkan toggle Call/Solver/Done/Post/Next terpisah. |
| Native solver sebelum Done | Diimplementasikan dan diuji dengan mock profil publik; masih perlu uji live. |
| Tidak lagi mengirim `PayCut(..., 5, ...)` langsung | Jalur lama dihapus; tidak ada fallback payload/rating. |
| Manual: satu toggle, ON sebelum melayani | Dipertahankan; tidak melakukan pemotongan/input otomatis. |
| Tidak menampilkan lokasi kepala perkiraan sebagai panduan presisi | Offset `AREA` dihapus. Teks order saja tidak menghasilkan marker posisi. |
| Batas/garis potong Manual yang benar-benar presisi | **Belum tersedia.** Schema strand, target, dan pemetaan geometri game aktual belum didapatkan. |
| Lima bintang / semua order khusus / full AFK | **Belum terbukti.** Dialog produk Finish dapat membutuhkan tindakan pemain. |

## Cara mencoba Auto Cut

1. Jalankan hanya satu hub. Rejoin bila masih ada loop/hook dari script lain; ini langkah menghindari konflik, bukan kesimpulan bahwa laporan v3.1 disebabkan versi lama.
2. Selesaikan onboarding/klaim shop. Tunggu karakter hidup dengan Humanoid dan HumanoidRootPart.
3. Jalankan **file `BarberEmpire.lua` v3.3.0 pembaruan ini**, lalu **Main → Auto Cut ON**. Perubahan lokal/branch yang belum di-push tidak otomatis muncul di loader `main`.
4. Lihat **Status Auto Cut**. Berbeda dari v3.1, Auto Cut **boleh memproses haircut yang sudah aktif** ketika lo memilih ON. Tidak perlu menutup haircut itu hanya karena dimulai manual.
5. Jika `WAIT_CUSTOMER` menyebut jalur Next/Call belum tersedia, dekati interaksi Call/kursi milikmu, atau mulai **satu** pelanggan lewat UI game. Controller akan membaca sesi CutStation aktif. Jangan menyalakan toggle shop untuk mengatasi API haircut yang tidak cocok.
6. Jika `WAIT_FINISH`, selesaikan pilihan/aplikasi produk lewat UI game. Script tidak memalsukan produk, stok, atau hasil apply dan tidak melompati dialog yang terdeteksi.
7. Jika tetap diam/`BLOCKED`, tekan **Main → Salin Laporan Auto Cut**. Kirim laporan dan status/rating yang benar-benar terlihat di game. Laporan juga tersedia di Debug dan UI cadangan.

Status tambahan yang perlu diperhatikan:

- `WAIT_INPUT`: fokuskan game dan tutup chat/menu; tidak ada solver/Done/Post/Next baru selama input pemain aktif.
- `WAIT_DONE` dengan alasan route tidak aman: rambut sudah diserahkan ke solver, tetapi Done otomatis tidak tersedia/konteks Return tidak aman. Tekan Done asli game sendiri sebelum batas tunggu, atau lepaskan seleksi GUI lain jika memakai fallback Return.
- `WAIT_VIDEO`: solver/Done sudah diserahkan, pembaca hasil belum siap. Periksa hasil game; jangan menganggap angka counter script sebagai rating dan jangan memulai pelanggan lain ketika hasil lama belum selesai.
- `WAIT_POST`: API post tidak tersedia; tekan Post asli game. Controller hanya dapat lanjut jika flag posted/Next yang sesuai kemudian teramati.

Rayfield adalah UI utama. Download/inisialisasi yang gagal atau menggantung mempunyai timeout dan UI native cadangan: tab Auto Cut + Manual, masing-masing satu toggle, status, Copy Diagnostics, Rescan, Unload. UI cadangan tidak memuat semua pengaturan shop/player.

### Alur native yang diperiksa

```text
DISCOVER → INITIALIZING → READY
                              ├─ sesi aktif → WAIT_UI / WAIT_SOLVER
                              │                   ↓
                              │                 SOLVING → CUTTING → WAIT_DONE / SUBMITTING
                              │                                               ↓
                              │                                     WAIT_FINISH / VERIFYING
                              │                                               ↓
                              └─ NEXT/CALL ← WAIT_NEXT ← POST_CUT / POSTING ← ClipTok
                                    ↓
                              WAIT_CUSTOMER → sesi aktif berikutnya

Error/timeout/aksi ambigu → BLOCKED (tetap terblokir sampai reset eksplisit)
```

- **Discovery:** hanya `ReplicatedStorage.HairLab.Client.CutStation` (ModuleScript) yang wajib. Retry pencarian setiap 2 detik, batas 20 detik; require single-flight/watchdog 8 detik. Exports CutStation yang tidak cocok memblokir dengan laporan. `ClipTok`/`Finish` masing-masing punya job opsional 8 detik; pencarian/validasi/error/timeout mereka tidak mematikan CutStation yang valid. Getters ClipTok yang error atau salah tipe dikarantina; module yang sama tidak dispam require. Modul yang baru muncul/diganti atau Rescan eksplisit dapat membuka binding baru. Watchdog membersihkan job yang sudah dimulai ketika OFF/mati, tetapi tidak memuat modul baru ketika OFF.
- **Sesi:** `CutStation.isActive()` adalah sumber utama, bukan hanya `CutHUD.Enabled`. Flag nil saat belum aktif dan UI nil yang belum dibuat diterima. UI aktif yang belum siap ditunggu sampai 25 detik. Karakter mati/belum lengkap menghasilkan `WAIT_CHARACTER`.
- **Solver:** tunggu 0.25 detik sejak sesi/UI teramati agar client sempat menyiapkan model, lalu panggil **`CutStation.autoPerfect()` sekali**. Interval settle mengikuti contoh publik; tidak membuktikan kesiapan seluruh versi game. Exception/return false/timeout tidak diabaikan.
- **Done:** setelah solver kembali, tunggu setidaknya **2.8 detik sejak sesi teramati** dan 0.15 detik setelah solver dikonsumsi. Ini margin konservatif, **bukan konstanta atau garansi resmi game**. Jika `ui().done.Face` belum terlihat/interaktif, tunggu `WAIT_DONE` maksimal 25 detik, bukan klik tombol lain.
- **Aktivasi Done, satu jalur saja:** (1) bila tersedia, **tepat satu fungsi callback berbeda** pada `ui().done.Face.Activated` dengan profil dua upvalue boolean/function; duplikasi entri fungsi yang sama didedup, callback disabled dilewati, beberapa kandidat berbeda memblokir; (2) jika tidak ditemukan profil tersebut, `firesignal` pada Activated tombol asli; (3) tanpa keduanya, satu down/up Return lewat VirtualInputManager yang didukung executor. Jalur keyboard hanya setelah solver/minimum waktu, pada sesi/karakter/UI/Cuts yang sama, Done benar-benar terlihat/interaktif dalam PlayerGui, window fokus, tidak ada textbox, Core menu diketahui tertutup, dan tidak ada seleksi GUI lain. Profil Return berasal dari contoh komunitas, bukan dokumentasi resmi game. Permission error tetap mungkin dan dilaporkan. Tidak ada MouseButton1Click tambahan, Enter global/retry, atau percobaan jalur berikutnya setelah aksi sudah diusahakan. Tidak ada kemampuan aktivasi sama sekali menghasilkan WAIT_DONE/manual completion terbatas, bukan menolak INIT/solver.
- **Handler game:** callback Done asli bisa yield selama Finish/produk. Callback yang diinspeksi maupun pemanggilan firesignal Done ditempatkan di thread dispatch terpisah dari job yang dapat dibatalkan, karena beberapa executor dapat menjalankan listener inline. OFF/unload/watchdog tidak membatalkan thread handler Done itu di tengah proses. Script hanya memiliki dan melepas input down/hold-nya sendiri. Error dispatch/callback yang tertangkap membuat BLOCKED lengket, tidak tertimpa sukses semu dan tidak mencoba Done alternatif.
- **Hasil:** setelah Done, menunggu ClipTok. Bila pemain menekan Done sendiri setelah solver, penutupan CutStation disertai Finish/ClipTok/kenaikan Cuts dapat mengunci progres tanpa mengirim Done script; perubahan Cuts saat cut masih aktif tetap dianggap sesi ambigu. Ini tidak menghasilkan penghitung Done script atau rating rekaan. Bila pembaca video tidak tersedia, WAIT_VIDEO memberi alasan modul, bukan mengulang solver/Done. Dialog Finish yang terbaca terbuka menghasilkan `WAIT_FINISH`, bukan Next atau return hasil apply palsu. Tanpa dialog yang dikenali, hasil yang tidak muncul selama 25 detik menghentikan loop. Setelah dialog terdeteksi selesai, waktu tunggu hasil dihitung ulang.
- **Video:** jika `_press` tersedia, panggil `ClipTok._press("post")` sekali hanya ketika `ui().ready == true` dan belum posted. Bila API post tidak ada, WAIT_POST meminta Post asli game tanpa mengulang haircut. Tunggu `ui().posted == true`, kemudian beri 1.2 detik untuk hasil UI siap sebelum Next. Flag posted yang muncul dari tindakan pemain tidak menambah penghitung Post milik script. Post terkirim juga tidak dianggap sudah dikonfirmasi oleh UI.
- **Next:** prioritas tombol `Next Customer` asli yang terlihat pada layar ClipTok/results ketika video sudah posted. Bila tidak ada, gunakan coordinator `nextCustomer` yang dibaca dari slot 2 `ClipTok._press`, **hanya setelah bentuk table/function valid**. Hasil ditutup lewat `_closeResults` asli. Untuk pemanggilan dari keadaan idle, probe Finish harus menunjukkan dialog tertutup. Slot/kode upvalue tidak pernah ditulis.
- Tanpa bridge tersebut, hanya prompt **Call + customer/chair**, atau **Call di Workspace.Customers**, dengan ownership lokal eksplisit dan jarak asli. Ownership ancestor `OwnerId` juga mencakup plot `Town.Plots` pada referensi publik; container Customers saja bukan izin ownership. Pilihan normal adalah fireproximityprompt; jika tidak tersedia, hanya InputHoldBegin/End native dengan HoldDuration asli finite 0–6 detik (batas lokal agar di bawah watchdog, bukan konstanta game). Tidak menulis durasi, memperluas range, teleport, atau NewCustomer mentah. Hold dilepas saat konteksnya tidak lagi aman. Next/Call yang telah didispatch ditunggu sampai 20 detik; tidak dispam jika gagal mengaktifkan CutStation.

Profil upvalue adalah **detail komunitas yang rapuh**, bukan API resmi. Bentuk yang valid secara tipe belum membuktikan semantik game tidak berubah. Ketidakcocokan perlu laporan live, bukan perluasan daftar tebakan.

### Penghitung dan rating

| Status/penghitung | Makna yang sebenarnya |
| --- | --- |
| Sesi | Sesi aktif diamati oleh controller. |
| Solver | Pemanggilan solver kembali tanpa error/false; bukan pengukuran akurasi rambut. |
| Done | Callback/event/shortcut Done diusahakan tanpa error dispatch yang dikenali; bukan acknowledgement pembayaran server. Done manual yang hanya diamati tidak menambah angka ini. |
| Hasil client | Sesudah Done, ClipTok terlihat pada client. Bukan receipt server atau rating. |
| Video posted | Flag posted pada UI game diamati setelah Post milik controller. |
| Lima bintang | **Tidak dihitung/dikarang.** Nilai yang muncul pada hasil game perlu diperiksa langsung. |

Tidak ada hook score, `getgc`, modifikasi upvalue, angka produk palsu, atau request rating 5. `leaderstats.Cuts` dipakai sebagai salah satu pengaman pergantian sesi, bukan bukti bintang. Cash/Clients umum tidak dipakai sebagai identitas haircut native karena dapat berubah dari staff/passive income.

### OFF, pergantian sesi, dan pemulihan

- **OFF:** tidak mendispatch aksi baru dan melepas key/hold yang sedang dimiliki script. Ini tidak dapat membatalkan game/server yang mungkin sudah terpicu. Sesi yang masih sama dapat dilanjutkan bila tetap aman. Penutupan sesi, pergantian karakter/UI Done, atau perubahan Cuts sebelum Done membuat sesi lama tidak diteruskan ke pelanggan pengganti.
- Identitas ini tetap berbasis pengamatan client (karakter, UI, counter, transisi), **bukan ID sesi server terverifikasi**. Transisi yang sepenuhnya luput di antara tick tidak dapat dijamin terdeteksi.
- Timeout/error ambigu tidak mengulang solver/Done/Post/Next. Coroutine lokal yang masih dimiliki script dibersihkan, tetapi efek game/server yang sudah dikirim tidak bisa ditarik kembali. Handler Done asli yang telah berjalan sengaja dibiarkan menyelesaikan alur game.
- **BLOCKED:** salin laporan dulu, OFF, selesaikan/pastikan sesi game kosong, lalu **Rescan** dan ON. Rescan ditolak ketika sesi native, Finish, atau ClipTok yang dikenali masih terbuka. Jika probe dialog tidak tersedia, pengguna tetap perlu memastikan sendiri tidak ada proses tertinggal.
- Re-execution membersihkan UI/koneksi lama dan memblokir sesi/request/video lama yang masih belum pasti. Hanya penghitung observasi dari engine native yang diwariskan; ledger/penghitung rating v3.0/v3.1 tidak diimpor.
- Unload memulihkan collision/WalkSpeed yang diubah script secara bersyarat, memutus koneksinya, dan menghapus UI panduan. Tidak mengklaim membatalkan transaksi/sesi server.

## Manual — satu toggle, tanpa lokasi tebakan

Buka **Manual → Manual Guide ON sebelum melayani**. Lo tetap menyambut pelanggan, equip alat, memilih guard, memotong, dan menekan Done sendiri. Panduan tidak mengirim remote, mengganti tool, menggerakkan kamera/mouse, atau menjalankan solver.

**Perubahan utama dari v3.1:** semua marker `AREA` berbasis offset `Head` sudah dihapus. Teks seperti `Top Scissors; Sides Clippers guard #2` boleh ditampilkan di kartu, tetapi **tidak cukup untuk menggambar lokasi potong presisi**.

- `TARGET_UNAVAILABLE`: alat/order terbaca, tetapi target strand numerik tidak ada. **Tidak ada titik/marker lokasi.** Ini bukan implementasi batas potong presisi yang selesai.
- `UNSUPPORTED`: order hanya nama/gambar hairstyle atau format belum dikenal. Tidak ada resep guard yang dikarang.
- `PARTIAL` / `guard ?`: alat/guard atau pelanggan belum terikat pasti. Jangan menganggap informasi yang hilang sebagai guard 1.
- `GUIDING`: hanya mungkin secara kondisional dengan part pelanggan + panjang current/target yang valid. Label/titik menunjuk **part/centre**, **bukan bidang, batas fade, atau garis potong presisi**. Dua angka panjang saja tidak cukup untuk merekonstruksi geometri potongan.
- Hijau berarti data yang terbaca sesuai target/harus dipertahankan; merah berarti konflik/terlalu pendek. Bukan jaminan seluruh haircut selesai atau lima bintang.

Schema game aktual belum ditangkap. Kontrak adapter berikut adalah **provisional, dengan fixture tes buatan**, bukan temuan bahwa game mengekspos field-field itu:

- Teks `OrderText`/`RequestText` di CutHUD, atau TextLabel terlihat dalam container Order/Request/Instructions/CustomerRequest/HaircutOrder/OrderDetails/StyleRequest/DesiredStyle/OrderText/RequestText/CustomerOrder/OrderLabel.
- Atribut deklaratif `GuideRegion`/`HairRegion`/`Region`, `RequiredTool`/`TargetTool`, `RequiredGuard`/`TargetGuard`. `Tool`/`Guard` generik hanya dalam konteks order, bukan tool selector atau alat yang sedang di-equip.
- Untuk part terikat: `CurrentLength`, `TargetLength`/`DesiredLength`, opsional `LengthTolerance`, `LengthUnit`/`TargetLengthUnit`, `DoNotCut`/`KeepLength`. Panjang tidak lengkap tidak menghasilkan marker. Satuan yang eksplisit berbeda ditolak; panjang tidak dikonversi menjadi guard.
- Rentang guard, mm, larangan ambigu, beberapa alat, alias yang bertentangan, atau heading/alat yang tidak terhubung ditandai unknown/konflik. Validasi guard 0–32 hanya batas input adapter, bukan daftar guard yang terbukti tersedia dalam game.

Binding pelanggan: referensi ObjectValue Customer/ActiveCustomer/CustomerModel/Client di CutHUD; jika tidak ada, satu viewport yang jelas Current/Customer/Client dan bukan reference/request preview; terakhir hanya satu pelanggan duduk yang ownership lokalnya eksplisit. Referensi nil/invalid/bertentangan, banyak kandidat, atau karakter pemain tidak diganti dengan NPC terdekat.

Warna alat: cyan Clippers, kuning Scissors, pink Razor, oranye Trimmer, ungu Sponge. Sponge tidak dianggap selesai hanya karena panjang cocok. Numeric part di dunia bisa memakai maksimal 24 Highlight dengan occlusion; viewport memakai proyeksi GUI/FOV, bukan klaim Highlight dapat dirender di dalam viewport. Maksimum 16 label terkelompok, plan 256 baris, poll 4 Hz, redraw 30 Hz. Occlusion seluruh geometri pada viewport **belum diselesaikan**. Kamera tidak diubah.

Manual ON menahan input Anti AFK dan semua aksi ancillary shop/post/tip/drop, termasuk saat menunggu pelanggan. Memilih Auto Cut mematikan Manual dan boleh mengambil alih sesi aktif setelah solver siap. Sesi/request Auto yang belum pasti menolak perpindahan ke Manual. Manual OFF, HUD ditutup, target streaming out, respawn, atau unload membersihkan marker lama. UI native cadangan tetap menyediakan tepat satu toggle Manual.

## Laporan untuk menyelesaikan diagnosis live

**Main → Salin Laporan Auto Cut** atau **Debug → Copy Diagnostics** menyalin laporan atas klik pengguna; jika clipboard gagal, laporan dicetak ke output executor. Tidak ada upload otomatis. Laporan mencakup:

- versi/engine, flag ON/OFF, status/alasan, umur tick Heartbeat dan error worker;
- kelas module yang benar-benar tersedia, bentuk/tipe exports dan UI, kapabilitas executor;
- flag active/UI/Done/ClipTok/Finish yang terakhir terbaca, state/quarantine modul opsional, konteks input/route Done dan Next, penghitung dan maksimal 40 transisi;
- probe Manual read-only: baris yang terbaca, maksimal 60 node CutHUD dan 32 part pelanggan terikat, nama/tipe atribut yang belum dikenal (bukan nilainya);
- bila native module sudah terikat dan executor mendukungnya: bentuk/tipe maksimal 24 captured slots dari **fungsi `autoPerfect` yang diketahui**, tanpa memanggil atau mengubah isi slot tersebut; executor bulk-only memakai indeks sparse 1–24, bukan menganggap daftar upvalue selalu rapat. Ini bahan pemetaan schema, bukan instruksi potong otomatis baru.

`Debug → Dump Manual Guide (read-only)` / `BarberEmpire.getManualEvidence()` memakai probe terbatas yang sama. Manual sendiri tidak memerlukan atau memuat ModuleScript untuk melakukan pembacaan HUD. Proses inspeksi tidak mengakses chat/CoreGui atau mengambil cookie/login. **Tinjau nama node dan isi error dari game/dependensi sebelum dibagikan**, karena error mentah bisa memuat konteks di luar kendali script.

Untuk melanjutkan sampai masalah benar-benar terkonfirmasi selesai, yang dibutuhkan:

1. Laporan saat Auto Cut ON dan gejala terjadi, bukan hanya “tidak jalan”. `Heartbeat=0` berbeda penyebab dengan `WAIT_CUSTOMER`, `WAIT_UI`, atau error API.
2. Screenshot **order + CutHUD pelanggan aktif**, lalu hasil/rating yang benar-benar muncul. Jangan hanya angka counter script.
3. Nama executor dan apakah ada dialog produk/dye/design/co-op. Tidak perlu password, cookie Roblox, token autentikasi, atau kredensial apa pun.

## Fitur opsional lainnya

Shop & Staff dan Player bukan syarat Auto Cut. Aksi shop tetap memerlukan prompt milik lokal, jarak asli, harga Cash jelas, dan saldo setelah belanja ≥ Reserve. Ownership/harga ambigu, Robux/premium, teleport/range palsu, dan fallback remote generik ditolak. TipJar tetap route terpisah yang opsional (`collect`) dengan single-flight/timeout/quarantine; tidak dipakai sebagai bukti haircut/rating. Drop hanya disentuh jika dekat dan ownership jelas.

Movement opt-in dipisahkan dari worker haircut: error noclip/WalkSpeed tidak boleh menghentikan controller sebelum tick pertama. Pengaturan default tidak memaksa WalkSpeed 16. Index Workspace disemai sekali dan diperbarui lewat DescendantAdded/Removing, bukan full scan per frame.

## Sumber riset — ditinjau 29 November 2026

Kode komunitas berikut **dibaca, tidak dieksekusi**. Tidak satu pun merupakan API resmi atau bukti keberhasilan pada client pengguna.

- [arimatea-alt/BarberEmpire/auto, e94ecf9cf227378797c872cba782167e6cba8a8a](https://github.com/arimatea-alt/BarberEmpire/blob/e94ecf9cf227378797c872cba782167e6cba8a8a/auto): CutStation `isActive/autoPerfect/ui`, Done Face callback, ClipTok `isOpen/ui/_press/_closeResults`, coordinator Next, dan probe Finish. **Tidak mengadopsi** hook `Finish.apply → 1`, penulisan upvalue produk, retry Done tanpa kepastian, atau raw NewCustomer fallback.
- [exlumiaa/exlumiaa-hub/games/barber-empire.luau, 8625cafe1e2875284f85be78f3b0c00188848a7a](https://github.com/exlumiaa/exlumiaa-hub/blob/8625cafe1e2875284f85be78f3b0c00188848a7a/games/barber-empire.luau): sumber lain memakai `require(HairLab.Client.CutStation)` dan `autoPerfect`. **Tidak mengadopsi** key gate, Enter global/retry, teleport, pembelian, atau otomasi lain dari sumber itu. Shortcut Return dan InputHoldBegin/End dipelajari, tetapi diterapkan dengan guard sesi/input/ownership/range dan release cleanup sendiri. Tidak mengandung schema batas strand Manual yang dibutuhkan.
- [inwphxxm/roblox-scripts/barber-empire-hub.lua, 18c12acf99ed376cea49ed614a309ef2ded02d1f](https://github.com/inwphxxm/roblox-scripts/blob/18c12acf99ed376cea49ed614a309ef2ded02d1f/barber-empire-hub.lua): referensi historis nama remote/CutHUD/TipJar. Jalur token/pay dan klaim skor di sana **bukan solver yang dapat membenarkan keberhasilan v3.1**.
- [Game resmi](https://www.roblox.com/games/129516203408961/Barber-Empire): gameplay strand/guard/order; tidak mempublikasikan schema client yang diperlukan untuk panduan batas potong.
- [Roblox creator-docs, 47ec857d6a0805124d089d3a2f68d970ccbf70d0](https://github.com/Roblox/creator-docs/tree/47ec857d6a0805124d089d3a2f68d970ccbf70d0/content/en-us/reference/engine/classes): Camera, GuiBase2d, Highlight untuk koordinat/rendering; GuiService MenuIsOpen/SelectedObject serta ProximityPrompt InputHoldBegin/End/HoldDuration untuk semantik konteks/hold. Dokumentasi ini bukan bukti schema order atau bahwa executor mengizinkan VirtualInputManager.
- [UNC NamingStandard, 305c31e4f469c056812c9f412c9a4d78293021bc](https://github.com/unified-naming-convention/NamingStandard/tree/305c31e4f469c056812c9f412c9a4d78293021bc/api): debug.getinfo/getupvalue/getupvalues dan getconnections. Mendokumentasikan value-only, sparse slots, Enabled/Function; bukan jaminan semua executor patuh atau bisa memicu Done.
- [Rayfield source, bdf4d9cab177263d10966a3d632fca1228cbcc77](https://github.com/SiriusSoftwareLtd/Rayfield/blob/bdf4d9cab177263d10966a3d632fca1228cbcc77/source.lua): window/toggle/paragraph dan `RayfieldLibrary:Destroy()`.

## Tes lokal yang dapat direproduksi

Hasil terakhir: **compile lolos; 63 tes core Auto + 98 tes core Manual + 180 tes runtime mock = 341 lolos, 0 gagal**. Stress test core menjalankan 100 trace lifecycle deterministik × 180 langkah. **Bukan tes Roblox, server, executor sebenarnya, bentuk potongan, pembayaran, atau lima bintang.** Fixture native mengikuti profil publik; fixture Manual tetap buatan, bukan capture schema game.

```bash
python3 tests/run_barber_tests.py
```

Prasyarat: Python 3 dan CLI resmi Luau **0.748** (`luau`, `luau-compile`). Bila binary tidak di PATH:

```bash
LUAU_BIN=/path/to/luau LUAU_COMPILE_BIN=/path/to/luau-compile python3 tests/run_barber_tests.py
```

Runner mengenali build lokal `.cache/luau-0.748/`. Toolchain dapat dibangun dari [Luau 0.748](https://github.com/luau-lang/luau/tree/0.748) dengan `make config=release luau luau-compile`. Tidak memerlukan login Roblox, paket Python/npm, atau jaringan ketika tes berjalan. Toolchain, hasil riset mentah, dan harness gabungan berada di `.cache/` yang diabaikan Git.

Runner meng-compile file yang dikirim, mengekstrak **core yang persis sama**, dan menjalankan script lengkap dalam mock Roblox/executor. Cakupan meliputi native solver/Done/post/Next, API hilang/nil/berubah, UI terlambat/tersembunyi, timeout, OFF/death/respawn/re-execution, callback/Activated Done yang yield/error, require video/Finish terisolasi (juga OFF/late completion), varian debug executor/false/sparse upvalue, guarded Return/keyup dan prompt hold/release, WAIT_DONE/manual completion tanpa submit ulang, interlock satu toggle, larangan raw haircut remotes, Manual tanpa marker perkiraan, proyeksi/occlusion/inset, pengaman belanja, HTTP fallback, dan cleanup. Kelulusan tes ini tidak boleh dipakai untuk mengatakan laporan pengguna sudah “clear”.
