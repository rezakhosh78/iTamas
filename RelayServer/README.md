<div dir="rtl">

# سرور ارتباط از راه دور iTamas (`RelayServer` — نسخه `v1.1.4`)

این پوشه شامل **دو روش کاملاً رایگان و رمزنگاری‌شده (AES-256-GCM سرتاسری)** برای اتصال اینترنتی بین اندروید و آیفون (تماس صوتی دوطرفه، پیامک، آنتن و کنترل شبکه) است:

> 🔒 **حریم خصوصی:** تمامی پیامک‌ها، صدای مکالمه، متریک‌های آنتن/باتری و دستورات شبکه **پیش از خروج از گوشی‌ها با کلید مشترک رمزنگاری می‌شوند** و سرور هیچ محتوایی را ذخیره یا رمزگشایی نمی‌کند.

---

## ☁️ روش ۱ (بدون نیاز به VPS و بدون ترمینال): ورکر کلادفلر (`CloudflareWorker/`)

می‌توانید فقط از طریق مرورگر و روی **پلن رایگان Cloudflare** سرور ریموت بسازید:
* **نصب ۱-کلیک (پیشنهادی برای تماس صوتی + پیامک):** کلیک روی دکمه **Deploy to Cloudflare** (ساخت خودکار `Durable Object` رایگان).
* **کپی‌پیست مستقیم `worker.js` + `KV` (بدون گیت‌هاب):** ساخت یک KV به نام `ITAMAS_KV` و کپی‌پیست فایل [`CloudflareWorker/worker.js`](./CloudflareWorker/worker.js) در ویرایشگر آنلاین کلادفلر.

📘 **راهنمای تصویری و گام‌به‌گام کامل:** [`CloudflareWorker/README.md`](./CloudflareWorker/README.md)

---

## 🖥️ روش ۲: راه‌اندازی روی سرور مجازی (VPS)

### اجرای مستقیم با Node.js (بدون نیاز به `npm install`)
```bash
cd RelayServer
PORT=8787 node server.js
```

### اجرای دائمی با Docker Compose
```bash
cd RelayServer
docker compose up -d --build
```

### سرویس دائمی لینوکس (`systemd`)
1. پوشه `RelayServer` را در `/opt/itamas-relay` کپی کنید.
2. فایل `itamas-relay.service` را در `/etc/systemd/system/` قرار دهید و اجرا کنید:
```bash
sudo systemctl daemon-reload
sudo systemctl enable --now itamas-relay
```

### تست سلامت سرور
آدرس زیر را در مرورگر باز کنید:
```text
http://YOUR_SERVER_IP:8787/health
```
در صورت اجرای صحیح، خروجی JSON با `"ok": true` نمایش داده می‌شود.

### فعال‌سازی SSL (`wss://` — پیشنهادی برای آیفون)
یک ساب‌دامین (مثلاً `relay.yourdomain.com`) به IP سرور متصل کرده و تنظیمات فایل `nginx.conf.example` را با Certbot فعال نمایید.

</div>
