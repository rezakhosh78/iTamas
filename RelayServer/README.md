<div dir="rtl">

# سرور ارتباط از راه دور iTamas (`RelayServer` — نسخه `v1.1.4`)

این سرور سبک و **بدون نیاز به هیچ پکیج خارجی (`Zero-Dependency Node.js`)** ارتباط امن و رمزنگاری‌شده (**AES-256-GCM سرتاسری**) بین گوشی اندروید و آیفون را از طریق اینترنت (جایگزین یا مکمل بلوتوث `VoBLE`) برقرار می‌کند.

> 🔒 **حریم خصوصی:** تمامی پیامک‌ها، وضعیت تماس‌ها، متریک‌های آنتن/باتری و دستورات شبکه **پیش از خروج از گوشی‌ها با کلید مشترک رمزنگاری می‌شوند** و سرور هیچ محتوایی را ذخیره یا رمزگشایی نمی‌کند.

---

## راه‌اندازی سریع روی سرور مجازی (VPS)

### روش ۱: اجرای مستقیم با Node.js (بدون نیاز به `npm install`)
```bash
cd RelayServer
PORT=8787 node server.js
```

### روش ۲: اجرای دائمی با Docker Compose
```bash
cd RelayServer
docker compose up -d --build
```

### روش ۳: سرویس دائمی لینوکس (`systemd`)
1. پوشه `RelayServer` را در `/opt/itamas-relay` کپی کنید.
2. فایل `itamas-relay.service` را در `/etc/systemd/system/` قرار دهید و اجرا کنید:
```bash
sudo systemctl daemon-reload
sudo systemctl enable --now itamas-relay
```

---

## تست سلامت سرور
آدرس زیر را در مرورگر باز کنید:
```text
http://YOUR_SERVER_IP:8787/health
```
در صورت اجرای صحیح، خروجی JSON با `"ok": true` نمایش داده می‌شود.

## فعال‌سازی SSL (`wss://` — پیشنهادی برای آیفون)
برای استفاده از `wss://` کافی است یک ساب‌دامین (مثلاً `relay.itamas.ir`) به IP سرور متصل کرده و تنظیمات فایل `nginx.conf.example` را با Certbot فعال نمایید.

## نحوه اتصال در اپلیکیشن اندروید و آیفون
1. در نسخه **اندروید** وارد مسیر **تنظیمات ← سرور از راه دور (Remote Server)** شوید.
2. آدرس سرور (مثلاً `wss://relay.yourdomain.com` یا `ws://IP:8787`) را وارد کنید، کلید فعال‌سازی را روشن کرده و روی **ذخیره و اتصال** بزنید.
3. دکمه **کپی اطلاعات اتصال** را بزنید و در نسخه **آیفون** (مسیر **تنظیمات ← سرور ارتباط از راه دور**) روی **جای‌گذاری از اندروید (Paste)** بزنید و اتصال را فعال کنید.

</div>

## Offline Wake Alerts (Bark)

Set `BARK_URL=https://api.day.app/YOUR_BARK_KEY` (or toggle and configure Bark directly inside the iOS app under **Settings → Remote Server**) to receive instant push alerts when iTamas was swiped closed from Recent Apps.
