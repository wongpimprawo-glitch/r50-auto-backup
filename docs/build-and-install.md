# Build และติดตั้งแอปทดลองลง iPad (ไม่ต้องใช้ Mac)

> **หมายเหตุ (ธ.ค. 2026):** Swift Playgrounds 4.7 บน iPadOS 27 มีบั๊ก "Prewarm failed / CurrentUser.txt"
> ซึ่งทำให้เปิดแอปไม่ได้เลย แม้แต่เทมเพลตของ Apple เอง ถ้าเจอบั๊กนี้ ให้ใช้ [การติดตั้งแบบ sideload จาก PC](sideload-install.md) แทน

GitHub Actions จะ build และตรวจโค้ดให้ทุกครั้งที่ push ถ้า build ผ่าน จะได้ไฟล์ `.swiftpm`
สองไฟล์ให้ดาวน์โหลด

| ไฟล์ | ใช้ทำอะไร |
|---|---|
| `R50Spike.swiftpm.zip` | แอปทดลองหลัก ใช้ทดสอบทุกอย่างยกเว้นการรันเบื้องหลัง |
| `R50SpikeBG.swiftpm.zip` | ตัวเดียวกัน บวกการทดสอบรันเบื้องหลัง (iPadOS 26+) |

ทั้งสองตัวมี bundle ID ต่างกัน จึงติดตั้งพร้อมกันได้

## ขั้นตอน

1. เปิดลิงก์เหล่านี้ใน Safari บน iPad **ไม่ต้องล็อกอิน GitHub**
   - แอปหลัก: https://github.com/wongpimprawo-glitch/r50-auto-backup/releases/download/spike-latest/R50Spike.swiftpm.zip
   - ตัวทดสอบรันเบื้องหลัง: https://github.com/wongpimprawo-glitch/r50-auto-backup/releases/download/spike-latest/R50SpikeBG.swiftpm.zip
   - หรือเปิดหน้ารวมที่ https://github.com/wongpimprawo-glitch/r50-auto-backup/releases/tag/spike-latest
   - ทุกครั้งที่ CI build ผ่าน ไฟล์ที่ลิงก์นี้จะถูกแทนด้วยเวอร์ชันล่าสุด
2. เปิดแอป **Files** ไปที่ Downloads แล้วแตะ `R50Spike.swiftpm.zip` เพื่อแตกไฟล์ จะได้โฟลเดอร์ `R50Spike.swiftpm`
3. แตะ `R50Spike.swiftpm` แล้วระบบจะเปิดใน **Swift Playgrounds**
   ถ้าไม่เปิดให้ ให้แตะค้างแล้วเลือก Share › Swift Playgrounds
4. ใน Playgrounds กด ▶ (Run) เพื่อเปิดแอป
5. ถ้าต้องการให้แอปมีไอคอนบนหน้าจอโฮม ให้เปิดเมนูของโปรเจกต์ใน Playgrounds แล้วเลือกคำสั่งติดตั้งลง iPad
   ชื่อเมนูอาจต่างกันในแต่ละเวอร์ชันของ Playgrounds
6. ทำซ้ำขั้นที่ 2–5 กับ `R50SpikeBG.swiftpm.zip` สำหรับการทดสอบรันเบื้องหลัง

(หน้า **Actions** › `spike-packages` ก็มีไฟล์เดียวกัน แต่ GitHub ให้ดาวน์โหลดเฉพาะคนที่ล็อกอินแล้ว
ถ้ายังไม่ล็อกอินจะขึ้น 404)

- ใช้ Apple ID ฟรีได้ ไม่ต้องสมัคร Apple Developer Program
- ตอนรันครั้งแรก Playgrounds อาจขอให้ล็อกอิน Apple ID

## ถ้า Playgrounds แจ้งข้อผิดพลาด

- **R50SpikeBG** เปิดไม่ได้ หรือ build ไม่ผ่าน แต่ **R50Spike** ใช้ได้
  - นี่ถือเป็นผลการทดสอบ ไม่ใช่ปัญหาที่ต้องแก้ แปลว่า Playgrounds ไม่ยอมรับการตั้งค่าสำหรับรันเบื้องหลัง
  - ให้ถ่ายภาพหน้าจอข้อความข้อผิดพลาดส่งมา
- **R50Spike** build ไม่ผ่านใน Playgrounds
  - ให้คัดลอกข้อความข้อผิดพลาดส่งมา
  - Playgrounds อาจใช้ SDK เก่ากว่า Xcode บน CI
