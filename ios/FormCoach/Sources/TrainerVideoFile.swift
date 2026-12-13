import CoreTransferable
import Foundation
import UniformTypeIdentifiers

struct TrainerVideoFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let size = try received.file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 250 * 1_024 * 1_024 else {
                throw VideoImportError.fileTooLarge
            }

            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let destination = documents.appendingPathComponent("trainer-\(UUID().uuidString).mov")
            try FileManager.default.copyItem(at: received.file, to: destination)
            do {
                var localCopy = destination
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try localCopy.setResourceValues(values)
            } catch {
                try FileManager.default.removeItem(at: destination)
                throw error
            }
            return TrainerVideoFile(url: destination)
        }
    }

    private enum VideoImportError: LocalizedError {
        case fileTooLarge

        var errorDescription: String? {
            "Choose a video smaller than 250 MB."
        }
    }
}
