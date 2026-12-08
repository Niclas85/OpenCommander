#if !targetEnvironment(macCatalyst)
import UIKit
import PhotosUI
import MediaPlayer

extension ViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard !results.isEmpty else { return }
        guard !mediaImportInProgress else {
            updateGlobalStatus(L10n.get("drop_busy"))
            return
        }
        do {
            let destination = try localMediaFolderURL()
            mediaImportInProgress = true
            showProgress(String(format: L10n.get("copying_items"), results.count), progress: 0)
            importPickedMedia(results, index: 0, destination: destination, imported: 0, failures: [])
        } catch {
            updateGlobalStatus(String(format: L10n.get("error_prefix"), error.localizedDescription))
        }
    }

    func importPickedMedia(_ results: [PHPickerResult], index: Int, destination: URL,
                                   imported: Int, failures: [String]) {
        guard results.indices.contains(index) else {
            mediaImportInProgress = false
            if let pane = mediaImportPane ?? activePane {
                openLocation(destination, in: pane, persistPath: false)
            } else {
                refreshAllPanes(clearSelectionIn: [])
            }
            if failures.isEmpty {
                finishProgress(String(format: L10n.get("copied_items"), imported))
            } else {
                finishProgress(String(format: L10n.get("media_import_partial"), imported, failures.count))
            }
            return
        }

        let provider = results[index].itemProvider
        let typeIdentifier = provider.registeredTypeIdentifiers.first { identifier in
            guard let type = UTType(identifier) else { return false }
            return type.conforms(to: .image) || type.conforms(to: .movie)
        }
        guard let typeIdentifier else {
            var updatedFailures = failures
            updatedFailures.append(provider.suggestedName ?? "media")
            importPickedMedia(results, index: index + 1, destination: destination,
                              imported: imported, failures: updatedFailures)
            return
        }

        provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { [weak self] temporaryURL, error in
            guard let self else { return }
            var nextImported = imported
            var nextFailures = failures
            if let temporaryURL {
                do {
                    let type = UTType(typeIdentifier)
                    var name = provider.suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if name.isEmpty { name = temporaryURL.lastPathComponent }
                    if (name as NSString).pathExtension.isEmpty, let ext = type?.preferredFilenameExtension {
                        name += ".\(ext)"
                    }
                    name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                    if name.isEmpty { name = "media-\(UUID().uuidString)" }
                    let output = self.uniqueURL(in: destination, name: name)
                    try FileManager.default.copyItem(at: temporaryURL, to: output)
                    nextImported += 1
                } catch {
                    nextFailures.append(provider.suggestedName ?? error.localizedDescription)
                }
            } else {
                nextFailures.append(provider.suggestedName ?? error?.localizedDescription ?? "media")
            }
            let progress = Int((Double(index + 1) / Double(results.count)) * 100)
            DispatchQueue.main.async {
                self.updateProgress(progress: progress)
                self.importPickedMedia(results, index: index + 1, destination: destination,
                                       imported: nextImported, failures: nextFailures)
            }
        }
    }
}

extension ViewController: MPMediaPickerControllerDelegate {
    func mediaPickerDidCancel(_ mediaPicker: MPMediaPickerController) {
        mediaPicker.dismiss(animated: true)
    }

    func mediaPicker(_ mediaPicker: MPMediaPickerController, didPickMediaItems mediaItemCollection: MPMediaItemCollection) {
        mediaPicker.dismiss(animated: true)
        guard !mediaItemCollection.items.isEmpty else { return }
        let player = MPMusicPlayerController.applicationMusicPlayer
        player.setQueue(with: mediaItemCollection)
        player.prepareToPlay { [weak self] error in
            DispatchQueue.main.async {
                if let error {
                    self?.updateGlobalStatus(String(format: L10n.get("error_prefix"), error.localizedDescription))
                } else {
                    player.play()
                    self?.updateGlobalStatus(String(format: L10n.get("music_playing"), mediaItemCollection.items.count))
                }
            }
        }
    }
}
#endif
