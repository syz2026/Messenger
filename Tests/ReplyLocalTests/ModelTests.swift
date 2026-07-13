import Foundation
import ReplyLocalCore

func runModelTests() {
    let gb: UInt64 = 1_073_741_824

    T.group("memory advisor: tier recommendations") {
        T.eq(MemoryAdvisor(physicalMemoryBytes: 8 * gb).recommendedTier, .compact)   // 8GB -> compact (E2B too big)
        T.eq(MemoryAdvisor(physicalMemoryBytes: 16 * gb).recommendedTier, .balanced) // FR-1 acceptance
        T.eq(MemoryAdvisor(physicalMemoryBytes: 24 * gb).recommendedTier, .balanced) // E4B is the top tier the registry ships
        T.eq(MemoryAdvisor(physicalMemoryBytes: 64 * gb).recommendedTier, .balanced)
        T.eq(MemoryAdvisor(physicalMemoryBytes: 4 * gb).recommendedTier, .compact)
    }

    T.group("memory advisor: never recommends a tier exceeding headroom") {
        let advisor = MemoryAdvisor(physicalMemoryBytes: 16 * gb)
        T.expect(advisor.fits(advisor.recommendedTier), "recommended tier must fit")
        T.eq(advisor.recommendedTier, .balanced)
        T.eq(advisor.selectableTiers(), [.compact, .efficient, .balanced])
    }

    T.group("memory advisor: 8GB Mac excludes Gemma 4 E2B") {
        let advisor = MemoryAdvisor(physicalMemoryBytes: 8 * gb)
        T.expect(!advisor.fits(.efficient), "8GB should not fit Gemma 4 E2B")
        T.eq(advisor.selectableTiers(), [.compact])
    }

    T.group("model tier catalog integrity") {
        for tier in ModelTier.allCases {
            T.expect(tier.huggingFaceRepo.contains("/"), "repo id for \(tier)")
            T.expect(tier.approxDownloadBytes > 0, "size for \(tier)")
            T.expect(!tier.modelName.isEmpty, "model name for \(tier)")
        }
        T.expect(ModelTier.compact.minMemoryGB < ModelTier.efficient.minMemoryGB)
        T.expect(ModelTier.efficient.minMemoryGB < ModelTier.balanced.minMemoryGB)
    }

    T.group("checksum: known SHA-256 vectors") {
        T.eq(ChecksumVerifier.sha256(of: Data("abc".utf8)),
             "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sha-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        T.eq(try ChecksumVerifier.sha256(of: tmp),
             "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    T.group("model storage: install marker, size, remove (FR-2/FR-3)") {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReplyLocalModels-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let storage = ModelStorage(baseDirectory: base)

        T.expect(!storage.isInstalled(.efficient), "should start uninstalled")
        let dir = try storage.prepareDirectory(for: .efficient)
        try Data(repeating: 0, count: 2048).write(to: dir.appendingPathComponent("model.safetensors"))
        // Essential files (config + tokenizer/chat-template) must exist before the
        // marker is meaningful — isInstalled requires both (see defect A below).
        try Data("{}".utf8).write(to: dir.appendingPathComponent("config.json"))
        try Data("{}".utf8).write(to: dir.appendingPathComponent("tokenizer_config.json"))
        try storage.markInstalled(.efficient)

        T.expect(storage.isInstalled(.efficient), "should be installed after marker + essential files")
        T.expect(storage.sizeOnDisk(.efficient) >= 2048, "size should reflect written bytes")
        T.eq(storage.installedTiers(), [.efficient])

        try storage.remove(.efficient)
        T.expect(!storage.isInstalled(.efficient), "remove should clear installation")
        T.eq(storage.sizeOnDisk(.efficient), 0)
    }

    T.group("model storage: stale marker with missing essentials is not installed (defect A)") {
        // A `.complete` marker alone must not report installed — otherwise
        // AppState/UI shows a tier as ready while MLX would silently fall back
        // to the HF registry/network because the snapshot isn't actually usable.
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReplyLocalModels-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let storage = ModelStorage(baseDirectory: base)

        let dir = try storage.prepareDirectory(for: .balanced)
        // Only weights present; no config/tokenizer/chat-template — an
        // incomplete/corrupted install that nonetheless got marked complete.
        try Data(repeating: 0, count: 16).write(to: dir.appendingPathComponent("model.safetensors"))
        try storage.markInstalled(.balanced)

        T.expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".complete").path),
                 "marker file should exist on disk")
        T.expect(!storage.isInstalled(.balanced),
                 "stale marker with missing essential files must not report installed")
        T.expect(!storage.installedTiers().contains(.balanced),
                 "tier with missing essentials must be absent from installedTiers")
    }

    T.group("model storage: usableSnapshotDirectory gates on installed + verified files") {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReplyLocalModels-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let storage = ModelStorage(baseDirectory: base)

        T.expect(storage.usableSnapshotDirectory(for: .balanced) == nil, "not installed -> nil")

        let dir = try storage.prepareDirectory(for: .balanced)
        try Data(repeating: 0, count: 16).write(to: dir.appendingPathComponent("model.safetensors"))
        try storage.markInstalled(.balanced)
        T.expect(storage.usableSnapshotDirectory(for: .balanced) == nil,
                 "installed but missing config/tokenizer/chat template -> nil")

        try Data("{}".utf8).write(to: dir.appendingPathComponent("config.json"))
        try Data("{}".utf8).write(to: dir.appendingPathComponent("tokenizer_config.json"))
        try Data("{}".utf8).write(to: dir.appendingPathComponent("tokenizer.json"))
        T.eq(storage.usableSnapshotDirectory(for: .balanced), dir,
             "installed + all essential files present -> the tier directory")

        try FileManager.default.removeItem(at: dir.appendingPathComponent("model.safetensors"))
        T.expect(storage.usableSnapshotDirectory(for: .balanced) == nil,
                 "installed but missing weights -> nil")
    }

    T.group("draft model: isEdited round-trips via initializer") {
        let id = UUID()
        let original = Draft(id: id, text: "Edited draft", tone: .warm, isEdited: true)
        let roundTrip = Draft(id: original.id, text: original.text, tone: original.tone, isEdited: original.isEdited)
        T.expect(roundTrip.isEdited, "isEdited should be preserved")
        T.eq(roundTrip.id, id)
    }
}
