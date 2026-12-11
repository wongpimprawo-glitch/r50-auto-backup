# ติดตั้งแอปทดลองด้วย Sideload จาก PC Windows (ทางสำรองแบบฟรี)

ใช้ทางนี้เมื่อ Swift Playgrounds เปิดแอปไม่ได้ ปัจจุบัน Playgrounds 4.7 บน iPadOS 27 มีบั๊ก
"Prewarm failed / CurrentUser.txt" ซึ่งเกิดกับทุกแอป รวมถึงเทมเพลตของ Apple เอง

**ข้อดี:** ไม่ต้องใช้ Playgrounds เลย และการทดสอบรันเบื้องหลังได้ผลแน่นอน เพราะตั้งค่าใน Info.plist ได้ครบ

**ข้อจำกัดของ Apple ID ฟรี:**
- แอปหมดอายุใน **7 วัน** ต้องติดตั้งซ้ำจาก PC
- ติดตั้งได้ไม่เกิน 3 แอปพร้อมกัน

## สิ่งที่ต้องมี

- PC Windows และสาย USB-C ต่อ iPad
- ไฟล์ `.ipa` ที่ CI build ให้ (ไม่ได้เซ็นไว้ Sideloadly จะเซ็นด้วย Apple ID ของคุณเอง)
  - https://github.com/wongpimprawo-glitch/r50-auto-backup/releases/download/spike-latest/R50Spike.ipa
  - https://github.com/wongpimprawo-glitch/r50-auto-backup/releases/download/spike-latest/R50SpikeBG.ipa
- โปรแกรม **Sideloadly** จากเว็บทางการ https://sideloadly.io
  - ให้ทำตามคำแนะนำบนเว็บเรื่องโปรแกรมที่ต้องลงคู่กัน (iTunes และ iCloud เวอร์ชันจากเว็บ Apple)
  - Sideloadly เป็นโปรแกรมของบุคคลที่สาม และคุณต้องกรอก Apple ID ลงไป
  - ถ้าไม่สบายใจ ใช้ Apple ID สำรองที่สร้างไว้สำหรับงานนี้โดยเฉพาะก็ได้

## ขั้นตอน

1. ต่อ iPad เข้ากับ PC ด้วยสาย แล้วปลดล็อก iPad
   ถ้ามีคำถาม "Trust This Computer?" ให้กด **Trust**
2. เปิด Sideloadly จะเห็น iPad ในช่อง iDevice
3. ลากไฟล์ `R50Spike.ipa` ใส่หน้าต่าง Sideloadly
4. กรอก Apple ID ในช่อง Apple account แล้วกด **Start**
   - Sideloadly จะถามรหัสผ่าน และอาจถามรหัสยืนยันสองชั้น ให้คุณกรอกเอง
5. รอจนขึ้น Done
6. บน iPad เปิด **Settings › Privacy & Security › Developer Mode** แล้วเปิดใช้
   - iPad จะรีสตาร์ท ทำแค่ครั้งแรกครั้งเดียว
7. บน iPad เปิด **Settings › General › VPN & Device Management** แตะชื่อ Apple ID ของคุณ แล้วกด **Trust**
8. เปิดแอป **R50Spike** จากหน้าจอโฮม
9. ทำข้อ 3–8 ซ้ำกับ `R50SpikeBG.ipa` สำหรับการทดสอบรันเบื้องหลัง
   - ข้อ 6–7 ไม่ต้องทำซ้ำ

## เมื่อครบ 7 วัน

ต่อ iPad เข้ากับ PC แล้วติดตั้ง `.ipa` ตัวเดิมซ้ำด้วย Sideloadly บันทึกในแอปจะยังอยู่

## ถ้ามีปัญหา

ถ่ายภาพหน้าจอข้อความใน Sideloadly หรือบน iPad ส่งมาได้เลย
