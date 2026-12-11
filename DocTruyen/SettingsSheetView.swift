import SwiftUI

struct SettingsSheetView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var showApiKeyPlain: Bool = false
    @State private var showPromptEditor: Bool = false
    @State private var showAppsScriptGuide: Bool = false
    @State private var showDriveAdvanced: Bool = false
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared
    @State private var showUnlockCodePlain: Bool = true

    /// Mã Apps Script nâng cấp: Hỗ trợ đọc chương/danh sách file, tạo thư mục, lưu .txt, tải ảnh bìa & ghi đè có LockService
    private let appsScriptSnippet = """
function doGet(e) {
  try {
    var action = (e && e.parameter && e.parameter.action) ? e.parameter.action : "read";
    if (action === "read" && e.parameter.fileId) {
      var file = DriveApp.getFileById(e.parameter.fileId);
      var content = file.getBlob().getDataAsString("UTF-8");
      return ContentService.createTextOutput(JSON.stringify({ok: true, name: file.getName(), content: content}))
        .setMimeType(ContentService.MimeType.JSON);
    }
    if (action === "list" && e.parameter.folderId) {
      var folder = DriveApp.getFolderById(e.parameter.folderId);
      var list = [];
      var folders = folder.getFolders();
      while (folders.hasNext()) {
        var f = folders.next();
        list.push({id: f.getId(), name: f.getName(), mimeType: "application/vnd.google-apps.folder"});
      }
      var files = folder.getFiles();
      while (files.hasNext()) {
        var fl = files.next();
        list.push({id: fl.getId(), name: fl.getName(), mimeType: fl.getMimeType()});
      }
      list.sort(function(a, b) { return a.name.localeCompare(b.name, undefined, {numeric: true}); });
      return ContentService.createTextOutput(JSON.stringify({ok: true, files: list}))
        .setMimeType(ContentService.MimeType.JSON);
    }
    return ContentService.createTextOutput(JSON.stringify({ok: true, status: "active"}))
      .setMimeType(ContentService.MimeType.JSON);
  } catch (err) {
    return ContentService.createTextOutput(JSON.stringify({ok: false, error: err.toString()}))
      .setMimeType(ContentService.MimeType.JSON);
  }
}

function findOrCreateSubFolder_(parentId, folderName) {
  var parent = parentId ? DriveApp.getFolderById(parentId) : DriveApp.getRootFolder();
  var existing = parent.getFoldersByName(folderName);
  if (existing.hasNext()) {
    return existing.next();
  }
  return parent.createFolder(folderName);
}

function doPost(e) {
  var lock = LockService.getScriptLock();
  lock.waitLock(30000);
  try {
    var data = JSON.parse(e.postData.contents);
    if (data.action === "read" && data.fileId) {
      var readFile = DriveApp.getFileById(data.fileId);
      var text = readFile.getBlob().getDataAsString("UTF-8");
      return ContentService.createTextOutput(JSON.stringify({ok: true, name: readFile.getName(), content: text}))
        .setMimeType(ContentService.MimeType.JSON);
    }
    if (data.action === "createFolder" && data.folderName) {
      var targetSub = findOrCreateSubFolder_(data.parentFolderId || data.folderId, data.folderName);
      return ContentService.createTextOutput(JSON.stringify({ok: true, folderId: targetSub.getId(), folderName: targetSub.getName()}))
        .setMimeType(ContentService.MimeType.JSON);
    }
    if (data.action === "create" || data.action === "upload") {
      var destFolder = null;
      if (data.folderId) {
        destFolder = DriveApp.getFolderById(data.folderId);
      } else if (data.folderName) {
        destFolder = findOrCreateSubFolder_(data.parentFolderId, data.folderName);
      } else if (data.parentFolderId) {
        destFolder = DriveApp.getFolderById(data.parentFolderId);
      } else {
        destFolder = DriveApp.getRootFolder();
      }
      var fName = data.fileName || ("Chuong_" + new Date().getTime() + ".txt");
      if (fName.toLowerCase().slice(-4) !== ".txt") { fName += ".txt"; }
      var overwrite = data.overwriteIfExists !== false;
      if (overwrite) {
        var matched = destFolder.getFilesByName(fName);
        if (matched.hasNext()) {
          var existFile = matched.next();
          existFile.setContent(data.content || "");
          return ContentService.createTextOutput(JSON.stringify({
            ok: true, updated: true, fileId: existFile.getId(), fileName: existFile.getName(),
            folderId: destFolder.getId(), folderName: destFolder.getName()
          })).setMimeType(ContentService.MimeType.JSON);
        }
      }
      var created = destFolder.createFile(fName, data.content || "", MimeType.PLAIN_TEXT);
      return ContentService.createTextOutput(JSON.stringify({
        ok: true, updated: false, fileId: created.getId(), fileName: created.getName(),
        folderId: destFolder.getId(), folderName: destFolder.getName()
      })).setMimeType(ContentService.MimeType.JSON);
    }
    if (data.action === "uploadImage") {
      var imgFolder = null;
      if (data.folderId) {
        imgFolder = DriveApp.getFolderById(data.folderId);
      } else if (data.folderName) {
        imgFolder = findOrCreateSubFolder_(data.parentFolderId, data.folderName);
      } else if (data.parentFolderId) {
        imgFolder = DriveApp.getFolderById(data.parentFolderId);
      } else {
        imgFolder = DriveApp.getRootFolder();
      }
      var imgName = data.fileName || "cover.jpg";
      var imgMime = data.mimeType || "image/jpeg";
      var bytes = Utilities.base64Decode(data.contentBase64 || "");
      var blob = Utilities.newBlob(bytes, imgMime, imgName);
      if (data.overwriteIfExists !== false) {
        var oldImgs = imgFolder.getFilesByName(imgName);
        while (oldImgs.hasNext()) {
          oldImgs.next().setTrashed(true);
        }
      }
      var savedImg = imgFolder.createFile(blob);
      return ContentService.createTextOutput(JSON.stringify({
        ok: true, fileId: savedImg.getId(), fileName: savedImg.getName(),
        folderId: imgFolder.getId(), folderName: imgFolder.getName()
      })).setMimeType(ContentService.MimeType.JSON);
    }
    var file = DriveApp.getFileById(data.fileId);
    file.setContent(data.content);
    if (data.newName) {
      file.setName(data.newName);
    }
    return ContentService.createTextOutput(JSON.stringify({ok: true}))
      .setMimeType(ContentService.MimeType.JSON);
  } catch (err) {
    return ContentService.createTextOutput(JSON.stringify({ok: false, error: err.toString()}))
      .setMimeType(ContentService.MimeType.JSON);
  } finally {
    lock.releaseLock();
  }
}
"""

    var body: some View {
        NavigationStack {
            Form {
                readerAppearanceSection
                disguiseKeypadSection
                geminiAISection
                driveSyncSection
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Ẩn bàn phím") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") {
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
        }
    }

    private var readerAppearanceSection: some View {
        Section("Giao diện đọc truyện") {
            Picker("Chủ đề màu sắc", selection: $viewModel.readerTheme) {
                ForEach(ReaderTheme.allCases) { theme in
                    Text(theme.title).tag(theme)
                }
            }

            HStack {
                Text("Cỡ chữ")
                Spacer()
                Text("\(Int(viewModel.storyFontSize)) pt")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.secondary)
                Stepper("", value: $viewModel.storyFontSize, in: 14...32, step: 1)
                    .labelsHidden()
            }
        }
    }

    private var disguiseKeypadSection: some View {
        Section {
            Toggle("Bật ngụy trang khi khóa / chuyển app", isOn: $disguiseManager.isEnabled)
                .font(.subheadline)

            if disguiseManager.isEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("Mã bấm để vào đọc truyện", systemImage: "lock.shield.fill")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Button(showUnlockCodePlain ? "Ẩn" : "Hiện") {
                            showUnlockCodePlain.toggle()
                        }
                        .font(.caption.weight(.semibold))
                    }

                    if showUnlockCodePlain {
                        TextField("Ví dụ: 1234 hoặc *123#", text: $disguiseManager.unlockCode)
                            .keyboardType(.phonePad)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                            .padding(8)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        SecureField("Ví dụ: 1234 hoặc *123#", text: $disguiseManager.unlockCode)
                            .keyboardType(.phonePad)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                            .padding(8)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    Text("Chỉ gồm số 0–9, * hoặc #. Nếu bỏ trống sẽ dùng mặc định 1234.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)

                Toggle("Tự mở ngay khi bấm đúng mã", isOn: $disguiseManager.autoUnlockOnMatch)
                    .font(.subheadline)

                Toggle("Hiện bàn phím ngay khi vừa mở app", isOn: $disguiseManager.lockOnLaunch)
                    .font(.subheadline)

                Toggle("Tự tạm dừng YouTube / TikTok khi ẩn app", isOn: $disguiseManager.pauseYouTubeOnDisguise)
                    .font(.subheadline)

                Button {
                    disguiseManager.activateDisguise(force: true)
                } label: {
                    Label("Thử giao diện bàn phím ngay", systemImage: "phone.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.green)
            }
        } header: {
            Text("Ngụy trang bàn phím")
        } footer: {
            if disguiseManager.isEnabled {
                Text(disguiseManager.autoUnlockOnMatch
                     ? "Khi khóa màn hình hoặc vuốt chuyển app, màn hình sẽ đổi sang bàn phím gọi điện. Bấm đúng mã (\(disguiseManager.effectiveUnlockCode)) để quay lại đọc truyện."
                     : "Khi khóa màn hình hoặc vuốt chuyển app, màn hình sẽ đổi sang bàn phím gọi điện. Bấm đúng mã rồi bấm nút Gọi xanh để quay lại đọc truyện.")
            }
        }
    }

    private var geminiAISection: some View {
        Section("Gemini AI") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("API Key", systemImage: "key.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Button(showApiKeyPlain ? "Ẩn" : "Hiện") {
                        showApiKeyPlain.toggle()
                    }
                    .font(.caption.weight(.semibold))
                }

                if showApiKeyPlain {
                    TextField("Dán mã AIzaSy...", text: $viewModel.geminiApiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.caption, design: .monospaced))
                        .padding(8)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    SecureField("Dán mã AIzaSy...", text: $viewModel.geminiApiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.caption, design: .monospaced))
                        .padding(8)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.vertical, 2)

            Picker("Model AI", selection: $viewModel.selectedGeminiModel) {
                ForEach(GeminiModelChoice.allCases) { model in
                    Text(model.displayName).tag(model)
                }
            }
            .pickerStyle(.menu)

            Toggle("Tự đổi model dự phòng khi hết Quota", isOn: $viewModel.autoSwitchTo31OnQuota)
                .font(.subheadline)

            DisclosureGroup("Câu lệnh dịch (Prompt)", isExpanded: $showPromptEditor) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Tùy chỉnh phong cách dịch")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            viewModel.resetPromptToDefault()
                        } label: {
                            Label("Mặc định", systemImage: "arrow.counterclockwise")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    TextEditor(text: $viewModel.translationPrompt)
                        .frame(height: 170)
                        .font(.system(size: 13))
                        .padding(6)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .padding(.top, 4)
            }
            .font(.subheadline)
        }
    }

    private var driveSyncSection: some View {
        let _ = viewModel.translatedRevisionTrigger
        let totalTranslated = LocalChapterStorage.shared.translatedCount(in: viewModel.chapters)
        let totalDriveSynced = LocalChapterStorage.shared.driveSyncedCount(in: viewModel.chapters)
        let unsyncedCount = LocalChapterStorage.shared.unsyncedTranslatedChapters(in: viewModel.chapters).count

        return Section("Google Drive & Đồng bộ") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: viewModel.isCloudOverwriteConfigured ? "checkmark.icloud.fill" : "icloud.slash")
                        .foregroundStyle(viewModel.isCloudOverwriteConfigured ? .green : .orange)
                    Text(viewModel.isCloudOverwriteConfigured
                         ? "Đã kết nối ghi đè Drive"
                         : "Chưa dán Link Apps Script")
                        .font(.subheadline.weight(.semibold))
                }

                TextField("Link Web App Apps Script (https://script.google.com/.../exec)", text: $viewModel.driveAppsScriptUrl)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.caption)
                    .padding(8)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                if !viewModel.chapters.isEmpty {
                    HStack(spacing: 6) {
                        Text("Đã dịch: \(totalTranslated)")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.14))
                            .foregroundStyle(.green)
                            .clipShape(Capsule())

                        Text("Lên Drive: \(totalDriveSynced)")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.blue.opacity(0.14))
                            .foregroundStyle(.blue)
                            .clipShape(Capsule())

                        if unsyncedCount > 0 {
                            Text("Chờ đẩy: \(unsyncedCount)")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.orange.opacity(0.16))
                                .foregroundStyle(.orange)
                                .clipShape(Capsule())
                        }
                    }
                }

                if viewModel.isSyncingToDrive || !viewModel.driveSyncStatusNote.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        if viewModel.isSyncingToDrive {
                            ProgressView(
                                value: Double(viewModel.driveSyncProgressCount),
                                total: Double(max(viewModel.driveSyncTotalCount, 1))
                            )
                            .tint(.blue)
                        }
                        Text(viewModel.driveSyncStatusNote)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(viewModel.driveSyncStatusNote.hasPrefix("⚠️") ? .orange : .secondary)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                if viewModel.isCloudOverwriteConfigured && !viewModel.chapters.isEmpty {
                    if viewModel.isSyncingToDrive {
                        Button(role: .destructive) {
                            viewModel.cancelDriveSync()
                        } label: {
                            Label("Dừng đồng bộ Drive", systemImage: "stop.circle.fill")
                                .font(.caption.weight(.bold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else {
                        HStack(spacing: 8) {
                            if unsyncedCount > 0 {
                                Button {
                                    Task {
                                        await viewModel.syncAllTranslatedChaptersToDrive(onlyUnsynced: true)
                                    }
                                } label: {
                                    Label("Đẩy bù \(unsyncedCount)", systemImage: "icloud.and.arrow.up.fill")
                                        .font(.caption.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)
                                .controlSize(.small)
                            }

                            Button {
                                Task {
                                    await viewModel.syncAllTranslatedChaptersToDrive(onlyUnsynced: false)
                                }
                            } label: {
                                Label("Ghi đè lại \(totalTranslated) chương", systemImage: "arrow.triangle.2.circlepath.icloud")
                                    .font(.caption.weight(.bold))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
            .padding(.vertical, 2)

            DisclosureGroup("Mã Google Apps Script chuẩn", isExpanded: $showAppsScriptGuide) {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        UIPasteboard.general.string = appsScriptSnippet
                        viewModel.showToast("Đã copy mã Apps Script mới nhất!")
                    } label: {
                        Label("Copy toàn bộ mã Apps Script", systemImage: "doc.on.doc")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    ScrollView {
                        Text(appsScriptSnippet)
                            .font(.system(size: 10, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 140)
                    .padding(8)
                    .background(Color(.tertiarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    Text("Dán vào script.google.com → Deploy → Web app (Tôi / Bất kỳ ai) → Copy link .../exec dán ở trên.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
            .font(.subheadline)

            DisclosureGroup("Đổi thư mục Drive & Nâng cao", isExpanded: $showDriveAdvanced) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Folder ID / Link thư mục Drive:")
                            .font(.caption.weight(.semibold))
                        TextField("Bỏ trống để dùng thư mục mặc định...", text: $viewModel.driveFolderIdOverride)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption)
                            .padding(8)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Drive API Key (tùy chọn):")
                            .font(.caption.weight(.semibold))
                        TextField("AIzaSy...", text: $viewModel.driveApiKeyOverride)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption)
                            .padding(8)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("OAuth Access Token (tùy chọn):")
                            .font(.caption.weight(.semibold))
                        TextField("ya29...", text: $viewModel.driveAccessToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption)
                            .padding(8)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    Button {
                        Task {
                            await viewModel.applyCustomDriveSettingsAndReload()
                        }
                    } label: {
                        Label("Áp dụng & Tải lại thư viện", systemImage: "arrow.clockwise.circle.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.vertical, 4)
            }
            .font(.subheadline)
        }
    }
}
