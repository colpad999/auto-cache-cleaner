# Auto Cache Cleaner

Magisk/KernelSU module untuk membersihkan cache aplikasi tertentu setelah aplikasi benar-benar berhenti berjalan. Sekarang dilengkapi KSU WebUI agar user bisa memilih aplikasi user, aplikasi sistem, atau semua paket tanpa edit file manual.

## Cara Kerja

- `service.sh` menunggu boot stabil, lalu menjalankan daemon ringan.
- Daemon membaca target dari `config/whitelist.txt` atau `config/blacklist.txt`.
- KSU WebUI mengelola `settings.conf`, `whitelist.txt`, dan `blacklist.txt`.
- Daemon membuat snapshot proses app secara berkala.
- Jika app yang sebelumnya berjalan sudah hilang, daemon menunggu `clean_delay_seconds`.
- Sebelum membersihkan, daemon cek ulang proses app. Jika app hidup lagi, clean dibatalkan.
- Yang dihapus hanya isi folder `cache/` dan, jika diaktifkan, `code_cache/`.
- Clean hanya dilakukan kalau ukuran cache lebih besar dari `min_cache_mb`.
- Satu event tutup aplikasi hanya menghasilkan maksimal satu clean.

## KSU WebUI

Setelah install dan reboot:

1. Buka KernelSU Manager atau KsuWebUI.
2. Masuk ke module `Auto Cache Cleaner`.
3. Buka WebUI.
4. Pilih mode:
   - `Manual`: pilih paket satu per satu.
   - `Aplikasi User`: semua aplikasi user dipantau otomatis, kecuali blacklist.
   - `Aplikasi Sistem`: aplikasi sistem dipantau otomatis, dengan proteksi bawaan.
   - `Semua Paket`: user + sistem dipantau otomatis, dengan proteksi bawaan.

Di WebUI tersedia pencarian paket, toggle pantau/kecualikan, clean manual per paket, pause/resume daemon, restart daemon, setting delay/threshold, dan log.

## Konfigurasi Manual

Default mode adalah whitelist. Tambahkan package name ke:

```text
config/whitelist.txt
```

Contoh:

```text
com.instagram.android
com.zhiliaoapp.musically
com.whatsapp
```

Untuk pause:

```sh
su -c 'touch /data/adb/auto_cache_cleaner/disable'
```

Untuk resume:

```sh
su -c 'rm -f /data/adb/auto_cache_cleaner/disable'
```

Alternatif permanen: set `enabled=0` di `config/settings.conf` atau rename `config/disable.example` menjadi `config/disable`.

Mode otomatis memakai:

```text
mode=blacklist
target_scope=user
```

Nilai `target_scope`:

```text
user
system
all
```

## Log

```sh
su -c 'tail -n 80 /data/adb/auto_cache_cleaner/logs/daemon.log'
su -c 'tail -n 80 /data/adb/auto_cache_cleaner/logs/service.log'
```

## Build Zip

Dari folder yang berisi `auto-cache-cleaner/`:

```sh
cd auto-cache-cleaner
zip -r9 ../auto-cache-cleaner-v1.1.0.zip . -x '*.DS_Store'
```

Install zip melalui Magisk Manager atau KernelSU Manager, lalu reboot.

## Catatan Safety

- Tidak menyentuh `files/`, `databases/`, `shared_prefs/`, atau app data penting lain.
- Tidak membuat ulang folder cache agar SELinux context bawaan aplikasi tetap aman.
- Paket inti seperti SystemUI, Play Services, Play Store, dan provider media/download tetap masuk blacklist bawaan.
- `post-fs-data.sh` hanya membuat folder runtime kecil, jadi risiko bootloop rendah.
- Jika terjadi masalah, disable module dari recovery/root manager atau buat file `/data/adb/auto_cache_cleaner/disable`.
