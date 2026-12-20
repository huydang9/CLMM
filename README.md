<div align="center">

<img src="docs/images/icon.png" width="128" alt="Biểu tượng CLMM">

# CLMM

**Dọn dẹp máy Mac nhẹ nhàng, an toàn, bằng tiếng Việt.**

Tìm rác, gỡ ứng dụng tận gốc, dọn tệp trùng lặp, dọn rác của công cụ lập trình và AI, và xem ổ đĩa đang bị chiếm bởi cái gì, chỉ trong vài cú bấm.

[**⬇️ Tải CLMM cho Mac**](https://github.com/huydang9/CLMM/releases/latest)

macOS 14 trở lên · Mac chip Apple và Mac Intel · Miễn phí

<br>

<img src="docs/images/smart-scan.png" width="800" alt="Màn hình Quét thông minh của CLMM">

</div>

## CLMM làm được gì?

| | |
| --- | --- |
| ✨ **Quét thông minh** | Bấm một nút: tìm rác cần dọn, tệp lớn lâu không dùng, tệp sót lại của ứng dụng đã xoá, tệp trùng lặp, và xem máy đang chạy nặng ở đâu. Bật, tắt từng tác vụ ngay trên màn hình quét. |
| 🧹 **Dọn dẹp** | Xoá bộ nhớ đệm, nhật ký, tệp tạm, bộ nhớ đệm trình duyệt và ứng dụng (Slack, Discord, VS Code…), bộ nhớ đệm và nhật ký của ứng dụng App Store và ứng dụng sandbox, bộ nhớ đệm macOS giữ cho ứng dụng khác trong `/private/var/folders`. Những thứ không chọn sẵn: ảnh, video Telegram đã tải, Media Cache của Adobe, bộ nhớ đệm Spotify, tệp đính kèm Mail đã mở, tệp cài đặt (`.plist`) bị hỏng, Thùng rác trên ổ cứng ngoài. |
| 🛠️ **Rác lập trình** | Rác Xcode (kể cả nhật ký thiết bị), bộ nhớ đệm npm, pnpm, Yarn, Bun, Corepack, gói npx, pip, Go, Cargo, Gradle, Maven, NuGet, RubyGems, trình duyệt kiểm thử của Puppeteer và Playwright… Tìm `node_modules` và thư mục build của dự án Rust, Swift, Gradle, CMake, .NET, Godot, Python (virtualenv, cache) ở bất kỳ đâu trong thư mục người dùng, kèm lần sửa cuối, để bạn tự chọn; bỏ qua thư mục có Git, khoá ký hoặc tệp Git đang theo dõi. Có thể nhờ Docker xoá build cache, xoá simulator không còn dùng được và simulator runtime không thiết bị nào cần, dọn bớt bản chụp nhanh (snapshot) Time Machine trên máy. **Quản lý Launch Agent**: xem mọi agent của bạn, dừng, tắt hoặc đưa vào Thùng rác. |
| 🤖 **Rác AI** | Bản Claude Code và Cursor CLI cũ, bộ nhớ đệm và thư mục tạm của Claude, Codex, Gemini, OpenCode…, tệp làm việc của từng phiên Claude Code trong `/tmp`. Mục **Lịch sử chat AI** liệt kê chat của agent và kết quả lệnh của phiên cũ, cùng các cuộc chat quá 30 ngày, hiện câu hỏi đầu tiên của mỗi cuộc chat để bạn nhận ra, và không bao giờ chọn sẵn. |
| 📦 **Ứng dụng** | Gỡ ứng dụng cùng toàn bộ tệp hỗ trợ đi kèm, kể cả báo cáo lỗi, tệp tạm và tệp trong `/Library` (macOS hỏi mật khẩu), không để lại rác. **Đặt lại** ứng dụng về như mới mà vẫn giữ ứng dụng, đặt lại quyền riêng tư của nó, thoát ứng dụng ngay trong CLMM. Xem lần dùng cuối và lọc ứng dụng lâu không dùng. Gỡ cả plug-in âm thanh, Quick Look, bảng tuỳ chọn. Mục **Tệp sót lại** tìm tệp của những ứng dụng bạn đã xoá bằng cách kéo vào Thùng rác. |
| 📄 **Tệp lớn & cũ** | Tìm tệp to lâu không sửa hoặc không mở, lọc theo loại; tệp tải về đã cũ; **Bộ cài đặt** (`.dmg`, `.pkg`, `.xip`…) kèm nhãn đang mount hay đã cài ứng dụng, và tệp tải dở; bản sao lưu iPhone, iPad (đánh dấu bản mới nhất, tách riêng bản hỏng); mô hình AI đã tải về bằng Ollama, LM Studio, Hugging Face, PyTorch, Whisper, Keras (theo tên, chỉ tính phần không mô hình nào khác dùng chung). Mục **Đám mây** xoá bản tải về của tệp iCloud Drive, Dropbox, OneDrive, Google Drive: tệp vẫn còn trên mây. |
| 🗂️ **Tệp trùng lặp** | Tìm các tệp giống hệt nhau, giữ lại một bản, xoá phần thừa. Nhóm lớn nhất hiện trước ngay khi quét, quét lại gần như tức thì. Lọc theo loại, chọn nhanh bản mới nhất, cũ nhất hoặc bản trong một thư mục để giữ. Tìm cả ảnh, video trùng trong thư viện **Ảnh**. |
| 🫧 **Bản đồ dung lượng** | Xem trực quan thư mục nào đang chiếm chỗ nhiều nhất (đọc nhiều thư mục cùng lúc, quét cả thư mục người dùng nhanh gấp khoảng 5 lần bản trước), tự cập nhật khi tệp thay đổi, đánh dấu tệp trên đám mây và cho biết dung lượng macOS có thể tự giải phóng. |
| 🔔 **Cảnh báo** | Nhắc nhẹ khi Thùng rác quá đầy, ổ đĩa sắp hết chỗ, máy thiếu bộ nhớ, máy lâu chưa khởi động lại hoặc lâu chưa quét. Mỗi loại tối đa một lần mỗi ngày. Bấm vào là mở đúng mục cần xem. |
| 📈 **Hiệu năng** | Theo dõi CPU, bộ nhớ, ổ đĩa (cả dung lượng có thể giải phóng) và ứng dụng nào đang ngốn RAM, tính cả các tiến trình phụ của nó (Chrome, Slack, ứng dụng Electron). |
| 🧭 **Thanh menu** | Xem CPU, bộ nhớ, ổ đĩa và **quét, dọn rác, dọn sạch Thùng rác ngay trên thanh menu**, không cần mở cửa sổ. Bấm ⌘Q, CLMM vẫn ở lại trên thanh menu để tiếp tục cảnh báo. |
| 🕘 **Lịch sử** | Xem lại mọi thứ đã dọn và khôi phục khi cần. |

<table>
  <tr>
    <td><img src="docs/images/cleanup.png" alt="Dọn dẹp"></td>
    <td><img src="docs/images/duplicates.png" alt="Tệp trùng lặp"></td>
  </tr>
  <tr>
    <td align="center"><b>Dọn dẹp</b>: chọn từng loại rác, xem từng thư mục</td>
    <td align="center"><b>Tệp trùng lặp</b>: luôn giữ lại một bản</td>
  </tr>
</table>

<table>
  <tr>
    <td><img src="docs/images/ai-history.png" alt="Lịch sử chat AI"></td>
    <td><img src="docs/images/space-map.png" alt="Bản đồ dung lượng"></td>
  </tr>
  <tr>
    <td align="center"><b>Lịch sử chat AI</b>: mỗi cuộc chat hiện câu hỏi đầu tiên, bạn tự chọn</td>
    <td align="center"><b>Bản đồ dung lượng</b>: thấy ngay thư mục nào to nhất</td>
  </tr>
</table>

<p align="center"><img src="docs/images/menu-bar.png" width="324" alt="Bảng trên thanh menu"><br><b>Thanh menu</b>: theo dõi máy và dọn rác chỉ với hai cú bấm</p>

## Có an toàn không?

CLMM được làm ra với nguyên tắc **thà bỏ sót còn hơn xoá nhầm**:

- 👀 **Bạn luôn xem trước.** Không có gì bị xoá nếu bạn chưa xem danh sách và bấm xác nhận.
- 🗑️ **Mọi thứ vào Thùng rác.** Tệp bị dọn được chuyển vào Thùng rác chứ không biến mất. Bấm **Hoàn tác** ngay sau khi dọn, hoặc **Khôi phục** trong mục Lịch sử, để lấy lại. Ngoại lệ: dọn chính Thùng rác (cả trên ổ ngoài) là xoá hẳn; ảnh trùng trong thư viện Ảnh vào mục **Đã xoá gần đây** của Ảnh; xoá bản tải về của tệp đám mây thì tệp vẫn còn trên mây. Các việc như xoá simulator hay dọn bớt bản chụp nhanh đều hỏi riêng và nói rõ là không hoàn tác được.
- 🛑 **Không đụng vào thứ quan trọng.** Mail, Tin nhắn, Safari, Keychain, iCloud, Dropbox, Google Drive, OneDrive… đều được bỏ qua. Rác của ứng dụng đang chạy, và thư mục mà một chương trình đang làm việc trong đó, cũng được để yên.
- 🙋 **Thứ khó lấy lại thì bạn tự chọn.** `node_modules`, lịch sử chat AI, ảnh và video đã tải của Telegram, bản sao lưu iPhone, bộ cài, tệp đám mây, tệp trong `/Library`… không bao giờ được chọn sẵn. Trí nhớ của Claude (`memory`) không bao giờ bị liệt kê.
- 🧐 **Kiểm tra lại trước khi xoá.** Nếu một tệp đã thay đổi kể từ lúc quét, hoặc kết quả quét đã cũ hơn 10 phút, CLMM sẽ không xoá.
- ✋ **Danh sách bỏ qua.** Thêm thư mục bạn muốn CLMM không bao giờ đụng tới trong **Cài đặt (⌘,)**.

## Cài đặt

1. **Tải về** từ [trang phát hành mới nhất](https://github.com/huydang9/CLMM/releases/latest):
   - `CLMM-x.x.x-arm64.dmg` nếu máy bạn dùng chip Apple (M1 trở lên): nhẹ bằng một nửa.
   - `CLMM-x.x.x.dmg` nếu máy dùng chip Intel, hoặc bạn không chắc: chạy được trên mọi máy Mac.

   Xem chip của máy trong menu Apple › **Giới thiệu về máy Mac này**.
2. **Mở tệp `.dmg`** rồi kéo biểu tượng CLMM vào thư mục **Applications**.
3. **Mở CLMM** từ Launchpad hoặc thư mục Applications.

Từ bản 1.0.0, CLMM tự kiểm tra bản mới mỗi ngày và hỏi trước khi cài. Muốn kiểm tra ngay thì chọn **CLMM › Kiểm tra cập nhật…**; tắt hoặc bật tự kiểm tra trong **Cài đặt (⌘,) › Cập nhật**.

### Lần đầu mở, macOS báo "không thể xác minh"?

Chuyện này là bình thường. CLMM chưa được Apple công chứng (việc này cần tài khoản nhà phát triển trả phí hằng năm), nên macOS hỏi lại cho chắc. Cách mở:

1. Bấm **Xong** để đóng thông báo.
2. Mở **Cài đặt hệ thống › Quyền riêng tư & Bảo mật**.
3. Kéo xuống dưới, bấm **Vẫn mở** cạnh dòng nói về CLMM, rồi nhập mật khẩu máy.

Chỉ cần làm một lần. Từ lần sau CLMM mở bình thường.

<details>
<summary>macOS báo CLMM "bị hỏng"?</summary>

<br>

Mở ứng dụng **Terminal**, dán dòng sau rồi nhấn Enter, sau đó mở lại CLMM:

```bash
xattr -dr com.apple.quarantine /Applications/CLMM.app
```

</details>

### Cho phép CLMM tìm được nhiều hơn

Một số bộ nhớ đệm, tệp đính kèm Mail và bản sao lưu iPhone nằm trong khu vực macOS bảo vệ. Khi CLMM hiện thông báo **Cấp quyền Truy cập toàn bộ ổ đĩa**, bấm **Mở Cài đặt** và làm theo hướng dẫn trên màn hình. Không cấp quyền thì CLMM vẫn chạy, chỉ là tìm được ít hơn.

Quyền truy cập thư viện **Ảnh** chỉ được hỏi khi bạn bấm Quét trong mục Tệp trùng lặp › Thư viện Ảnh.

## Câu hỏi thường gặp

<details>
<summary><b>Dọn xong thì máy có chạy nhanh hơn không?</b></summary>

<br>

Bạn sẽ có thêm chỗ trống trên ổ đĩa, điều này giúp ích khi ổ gần đầy. Bộ nhớ đệm sẽ được ứng dụng tự tạo lại khi cần, nên lần mở đầu tiên sau khi dọn có thể chậm hơn một chút.
</details>

<details>
<summary><b>Tôi lỡ xoá nhầm, lấy lại thế nào?</b></summary>

<br>

Vào mục **Lịch sử** trong CLMM và bấm **Khôi phục**, hoặc mở Thùng rác và kéo tệp ra. Chỉ khi bạn chọn dọn chính **Thùng rác** thì tệp mới bị xoá hẳn, và mục này không bao giờ được chọn sẵn.
</details>

<details>
<summary><b>Đổi sang tiếng Anh được không?</b></summary>

<br>

Được. Vào **Cài đặt (⌘,) › Ngôn ngữ**, chọn **English** rồi bấm **Khởi động lại**.
</details>

<details>
<summary><b>Bấm ⌘Q mà CLMM vẫn còn trên thanh menu?</b></summary>

<br>

Đúng vậy, để cảnh báo và bảng trên thanh menu vẫn chạy. ⌘Q chỉ đóng cửa sổ và ẩn biểu tượng trên Dock. Muốn thoát hẳn, bấm biểu tượng CLMM trên thanh menu rồi bấm **Thoát**. Không thích cách này thì tắt **Vẫn ở trên thanh menu khi thoát** trong **Cài đặt (⌘,) › Cảnh báo**. Khi đăng xuất, khởi động lại hay tắt máy, CLMM luôn thoát hẳn.
</details>

<details>
<summary><b>Dọn lịch sử chat AI có an toàn không?</b></summary>

<br>

Mục này không bao giờ được chọn sẵn, vì xoá rồi thì không mở lại (`claude --resume`) hay đọc lại cuộc chat đó được nữa. Có hai loại:

- **Chat của agent và kết quả lệnh** của phiên không dùng từ 7 ngày: cuộc chat chính vẫn giữ, nên vẫn resume được.
- **Cuộc chat cũ hơn 30 ngày**: Claude Code mặc định cũng tự xoá chúng ở mốc này.

Phiên đang chạy và trí nhớ của Claude không bao giờ bị liệt kê. Mọi thứ vào Thùng rác, nên lỡ tay vẫn khôi phục được.
</details>

<details>
<summary><b>Cảnh báo Thùng rác và ổ đĩa hoạt động thế nào?</b></summary>

<br>

Khi CLMM đang chạy (biểu tượng trên thanh menu), nó thỉnh thoảng kiểm tra Thùng rác và dung lượng còn trống. Mặc định CLMM báo khi Thùng rác lớn hơn 2 GB, hoặc khi dung lượng trống xuống dưới khoảng 10% ổ đĩa. Mỗi loại cảnh báo hiện tối đa một lần mỗi ngày, và chỉ hiện lại sau khi tình trạng đã ổn rồi lại vượt ngưỡng. Bấm vào cảnh báo sẽ mở mục **Dọn dẹp** hoặc **Quét thông minh**; CLMM không tự xoá hay dọn sạch Thùng rác.

Ngoài ra còn có nhắc khởi động lại khi máy chạy liền hơn 14 ngày, nhắc khi đã 14 ngày chưa quét, và cảnh báo thiếu bộ nhớ (tắt sẵn, vì máy nặng việc là chuyện bình thường). Đổi ngưỡng hoặc tắt từng cảnh báo trong **Cài đặt (⌘,) › Cảnh báo**. Lần đầu có cảnh báo, macOS sẽ hỏi bạn có cho CLMM gửi thông báo không. Để đọc được Thùng rác, CLMM cần quyền **Truy cập toàn bộ ổ đĩa**; thiếu quyền này thì cảnh báo Thùng rác chỉ im lặng.
</details>

<details>
<summary><b>Mục Đám mây xoá gì?</b></summary>

<br>

Chỉ xoá **bản tải về trên máy** của tệp iCloud Drive, Dropbox, OneDrive, Google Drive, Box. Tệp vẫn nằm trên mây và tự tải lại khi bạn mở. Tệp chưa tải lên xong, đang mở trong một ứng dụng hoặc được đặt "luôn giữ trên máy" thì không chọn được.
</details>

<details>
<summary><b>Đặt lại ứng dụng khác gì gỡ cài đặt?</b></summary>

<br>

**Đặt lại** giữ nguyên ứng dụng, chỉ đưa dữ liệu của nó (cài đặt, phiên đăng nhập, dữ liệu trên máy) vào Thùng rác, để ứng dụng mở lên như mới cài. Hữu ích khi một ứng dụng bị lỗi lặt vặt. Ứng dụng phải được thoát trước; CLMM có nút **Thoát** ngay trong mục Ứng dụng.
</details>

<details>
<summary><b>CLMM có gửi dữ liệu của tôi đi đâu không?</b></summary>

<br>

Không. CLMM chạy hoàn toàn trên máy bạn, không cần tài khoản và không gửi gì lên mạng.
</details>

<details>
<summary><b>Gỡ CLMM thế nào?</b></summary>

<br>

Bấm biểu tượng CLMM trên thanh menu, chọn **Thoát**, rồi kéo **CLMM** trong thư mục Applications vào Thùng rác. Muốn xoá sạch cả lịch sử và cài đặt, xoá thêm thư mục `~/Library/Application Support/DonDep` và tệp `~/Library/Preferences/com.huydang.DonDep.plist`.
</details>

## Dành cho lập trình viên

CLMM viết bằng Swift và SwiftUI. Cách hoạt động, các quy tắc an toàn, cách build, chạy test, dịch và phát hành có trong [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) (tiếng Anh).

```bash
./scripts/build-app.sh && open build/CLMM.app
```

## Tham khảo

Một số ý tưởng về nơi tìm rác được tham khảo từ [mac-cleaner-cli](https://github.com/guhcostan/mac-cleaner-cli). Mã nguồn của CLMM được viết riêng.

## Giấy phép

CLMM miễn phí và mã nguồn mở theo [giấy phép MIT](LICENSE): bạn được dùng, sửa và chia sẻ lại thoải mái.

---

<details>
<summary>🇬🇧 English</summary>

<br>

**CLMM** is a free, native Mac cleaner in English and Vietnamese. It finds junk and caches, developer junk (Xcode, package manager caches, `node_modules` and the build output of Rust, Swift, Gradle, CMake, .NET, Godot and Python projects anywhere in your home folder, unavailable simulators and unused runtimes, Time Machine local snapshots, a Launch Agents manager) and AI tool leftovers (old Claude Code and Cursor CLI versions, Claude Code's per-session temporary files, and an opt-in AI Chat History list of old agent chats and conversations). It uninstalls or resets apps and plug-ins with their support files (crash reports, temporary items, files in /Library through Finder's password prompt, privacy permissions), finds large, old and duplicate files (Photos library included), installers and unfinished downloads, iOS backups and forgotten AI models (Ollama, LM Studio, Hugging Face, PyTorch, Whisper, Keras), removes the local downloads of iCloud Drive and cloud storage files while keeping them in the cloud, maps disk usage live, shows performance and gently alerts you when the Trash grows large, the disk is nearly full, memory runs short, or the Mac hasn't restarted or been scanned for a while. Its menu bar panel can scan, clean and empty the Trash on its own, and ⌘Q leaves it running there (Quit in the panel quits for good). Nothing is removed without your review, and everything goes to the Trash so it can be put back.

[Download the latest release](https://github.com/huydang9/CLMM/releases/latest) (macOS 14 or later): `CLMM-x.x.x-arm64.dmg` for Apple silicon, `CLMM-x.x.x.dmg` for any Mac. The app isn't notarized yet: on first launch, open **System Settings › Privacy & Security** and click **Open Anyway**. The app starts in Vietnamese; switch with **Settings (⌘,) › Language › English**. From 1.0.0 it checks for a new version once a day and asks before installing it (**CLMM › Check for Updates…**, **Settings › Updates**).

Developer documentation: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md). Some ideas about where junk lives come from [mac-cleaner-cli](https://github.com/guhcostan/mac-cleaner-cli); CLMM's code is its own. Free and open source under the [MIT License](LICENSE).
</details>
