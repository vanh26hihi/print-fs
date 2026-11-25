# Transactions Viewer v3

Tool PowerShell xử lý lại giao dịch lỗi trên máy booth: gen lại ảnh, đẩy giao dịch lên Admin, đẩy lại ảnh gốc selfbooth, in lại, chạy lại cam, IIS reset. Tool đọc DB local và gọi API có sẵn của BE (`processimage`, `processvideo`, `printimage`, `upload-image`), không sửa source BE.

## Chạy

```bash
powershell -ExecutionPolicy Bypass -File "export-json-v2.ps1"
```

Lần đầu tool tự tìm thư mục BE (có `Web.config`) ở `D:\FunStudio\deploy\be-photobooth-deploy`, không thấy thì hỏi. Thư mục ảnh, DB, ApiUrl, BoothCode đọc từ `Web.config` (biến môi trường cùng tên đè lên).

## Dùng

1. Lọc "Chưa lên Admin".
2. Tick các giao dịch (hoặc chọn 1 dòng). Bấm vào 1 dòng để xem chẩn đoán.
3. Bấm **Tự xử lý**: đủ file thì đẩy, thiếu ảnh thì gen lại rồi đẩy, đẩy lại ảnh gốc selfbooth lỗi. Kết quả ở tab Nhật ký.

**Gen ảnh** mở cửa sổ xem trước các ảnh khách đã chọn trước khi gen. **Chạy lại cam** và **IIS reset** cần quyền admin (hiện UAC).

## Cấu hình (`export-json.settings.json`, không commit)

| Khoá | Mặc định | Ý nghĩa |
|---|---|---|
| `DeployDir` | tự tìm | Thư mục BE đang chạy |
| `BeUrl` | `PrintApi` trong Web.config | Địa chỉ BE tool gọi |
| `ExpectedApiUrl` | `https://api.funstudio.vn/` | Admin đúng; BE trỏ khác thì tool cảnh báo |
| `ServiceApiUrls` | `.vn`, `api-v2.funstudio.vn` | Địa chỉ hợp lệ cho service FSAsyncTransaction |
| `CameraAppPool` | `FS.BackEnd-Devices` | App pool BE máy ảnh |
| `CameraPort` | `8088` | Cổng BE máy ảnh |

Log ghi ở `<thư mục cha của FolderImage>\Logs\process-api.log`.

Mật khẩu đăng nhập của tool nằm trong file script: chỉ để repo ở chế độ private.
