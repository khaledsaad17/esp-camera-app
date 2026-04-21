# 📱 ESP Camera Server - دليل التثبيت الكامل

## المتطلبات الأساسية

| الأداة | الرابط | ملاحظات |
|--------|--------|---------|
| Flutter SDK | https://flutter.dev/docs/get-started/install | اختار Windows أو Mac حسب جهازك |
| Android Studio | https://developer.android.com/studio | للبناء والتشغيل |
| كابل USB | - | لتوصيل موبايلك بالكمبيوتر |

---

## الخطوة 1: تثبيت Flutter

1. روح الموقع: https://flutter.dev/docs/get-started/install
2. حمّل الـ SDK المناسب لنظامك
3. فك الضغط وضيف Flutter في الـ PATH بتاع جهازك
4. افتح Terminal واكتب:
   ```
   flutter doctor
   ```
   ✅ لو اتطبعت كلها OK فأنت جاهز

---

## الخطوة 2: تحضير موبايلك

**على موبايل الأندرويد:**
1. افتح الإعدادات → عن الهاتف
2. اضغط على "رقم الإصدار" 7 مرات متتالية
3. هيطلع لك رسالة "أنت الآن مطور"
4. ارجع للإعدادات → خيارات المطوّر
5. فعّل "تصحيح USB"

---

## الخطوة 3: تشغيل التطبيق

افتح Terminal في مجلد المشروع وشغّل الأوامر دي بالترتيب:

```bash
# 1. تحميل المكتبات
flutter pub get

# 2. توصيل الموبايل بالـ USB وبعدين:
flutter devices
# هيطلع اسم موبايلك - خد معاه

# 3. تشغيل التطبيق
flutter run
```

---

## الخطوة 4: معرفة IP الموبايل

لما التطبيق يشتغل، هيظهر لك IP الموبايل مباشرة في الشاشة.

أو ممكن تعرفه من الموبايل نفسه:
- إعدادات → Wi-Fi → اضغط على الشبكة المتصل بيها → هيطهرلك "عنوان IP"

---

## الخطوة 5: كود ESP32

في كود الـ ESP32 بتاعك، استبدل IP بالـ IP الظاهر في التطبيق:

```cpp
#include <WiFi.h>
#include <HTTPClient.h>

const char* ssid = "اسم الواي فاي";
const char* password = "كلمة المرور";
const char* serverUrl = "http://192.168.1.XXX:8080/capture"; // غير XXX

void setup() {
  Serial.begin(115200);
  WiFi.begin(ssid, password);
  while (WiFi.status() != WL_CONNECTED) {
    delay(500);
    Serial.print(".");
  }
  Serial.println("WiFi connected!");
}

void loop() {
  // لما تجيك إشارة من الـ Sensor:
  if (sensorTriggered) {
    HTTPClient http;
    http.begin(serverUrl);
    int httpCode = http.GET();
    Serial.println("Response: " + String(httpCode));
    http.end();
    delay(5000); // انتظر 5 ثواني قبل التصوير التاني
  }
}
```

---

## كيف يشتغل التطبيق؟

```
ESP32 Sensor يتحرك
        ↓
ESP32 يبعت GET /capture
        ↓
موبايلك يستقبل الطلب (Port 8080)
        ↓
التطبيق يفتح الكاميرا ويصور
        ↓
يبعت الصورة POST لـ:
http://81.10.4.62:8000/predict/upload
(كـ form-data بـ key اسمه "file")
        ↓
يعرض رد السيرفر على الشاشة
```

---

## ملاحظات مهمة

⚠️ **الموبايل والـ ESP32 لازم يكونوا على نفس الـ Wi-Fi**

⚠️ **التطبيق لازم يكون مفتوح ومش في الـ background** (الـ Android بيقطع الـ server لو التطبيق في الخلفية)

⚠️ **الشاشة مش هتطفى** لأن التطبيق بيحافظ عليها مضاءة

💡 **للاختبار:** في التطبيق في الأسفل زر "اختبار التصوير" يصور ويبعت من غير ما تحتاج ESP

---

## لو بناء APK من غير كمبيوتر

ممكن تستخدم GitHub Codespaces أو Replit لبناء الـ APK، بس الطريقة الأسهل هي تثبيت Flutter على جهازك.

---

## مشاكل شائعة وحلولها

| المشكلة | الحل |
|---------|------|
| `flutter: command not found` | أضف Flutter لـ PATH |
| `No devices found` | تأكد من تفعيل USB Debugging |
| `Camera permission denied` | امنح صلاحية الكاميرا من الإعدادات |
| `Connection refused` | تأكد إن الموبايل والـ ESP على نفس الـ Wi-Fi |
| السيرفر بيوقف في الخلفية | خلّي الشاشة مضاءة والتطبيق مفتوح |
