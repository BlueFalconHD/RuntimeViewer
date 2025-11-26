//
//  MainViewModel.swift
//  RuntimeViewerUsingAppKit
//
//  Created by JH on 2024/6/4.
//

import AppKit
import RuntimeViewerCore
import UniformTypeIdentifiers
import RuntimeViewerArchitectures
import RuntimeViewerApplication
import RuntimeViewerCommunication

enum MessageError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case let .message(message):
            return message
        }
    }
}

class MainViewModel: ViewModel<MainRoute> {
    struct Input {
        let sidebarBackClick: Signal<Void>
        let contentBackClick: Signal<Void>
        let saveClick: Signal<Void>
			let exportAllClick: Signal<Void>
        let switchSource: Signal<Int>
        let generationOptionsClick: Signal<NSView>
        let fontSizeSmallerClick: Signal<Void>
        let fontSizeLargerClick: Signal<Void>
        let loadFrameworksClick: Signal<Void>
        let installHelperClick: Signal<Void>
        let attachToProcessClick: Signal<Void>
    }

    struct Output {
        let sharingServiceItems: Observable<[Any]>
        let isSavable: Driver<Bool>
        let isSidebarBackHidden: Driver<Bool>
        let runtimeSources: Driver<[RuntimeSource]>
        let selectedRuntimeSourceIndex: Driver<Int>
    }

    var completeTransition: Observable<SidebarRoute>? {
        didSet {
            completeTransitionDisposable?.dispose()
            completeTransitionDisposable = completeTransition?.map { if case let .selectedObject(runtimeObject) = $0 { runtimeObject } else { nil } }.bind(to: $selectedRuntimeObject)
        }
    }

    var completeTransitionDisposable: Disposable?
    
    let selectedRuntimeSourceIndex = BehaviorRelay(value: 0)

    let runtimeEngineManager = RuntimeEngineManager.shared

    @Observed
    var selectedRuntimeObject: RuntimeObjectType?

		func transform(_ input: Input) -> Output {
        rx.disposeBag = DisposeBag()

        input.loadFrameworksClick.emitOnNext { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                let openPanel = NSOpenPanel()
                openPanel.allowedContentTypes = [.framework]
                openPanel.allowsMultipleSelection = true
                openPanel.canChooseDirectories = true
                let result = await openPanel.begin()
                guard result == .OK else { return }
                openPanel.urls.forEach { url in
                    do {
                        try Bundle(url: url)?.loadAndReturnError()
                        self.appServices.runtimeEngine.reloadData()
                    } catch {
                        print(error)
                        NSAlert(error: error).runModal()
                    }
                }
            }
        }
        .disposed(by: rx.disposeBag)
        input.installHelperClick.emitOnNext { [weak self] in
            guard let self else { return }
            Task {
                do {
                    try await RuntimeHelperClient.shared.install()
                } catch {
                    print(error)
                    self.errorRelay.accept(error)
                }
            }
        }
        .disposed(by: rx.disposeBag)

        input.fontSizeSmallerClick.emitOnNext {
            AppDefaults[\.themeProfile].fontSizeSmaller()
        }
        .disposed(by: rx.disposeBag)
        input.fontSizeLargerClick.emitOnNext {
            AppDefaults[\.themeProfile].fontSizeLarger()
        }
        .disposed(by: rx.disposeBag)
        input.attachToProcessClick.emitOnNextMainActor { [weak self] in
            guard let self else { return }
            if SIPChecker.isDisabled() {
                router.trigger(.attachToProcess)
            } else {
                errorRelay.accept(MessageError.message("SIP is enabled. Please disable SIP to attach to process."))
            }
        }
        .disposed(by: rx.disposeBag)
		input.sidebarBackClick.emit(to: router.rx.trigger(.sidebarBack)).disposed(by: rx.disposeBag)
        input.contentBackClick.emit(to: router.rx.trigger(.contentBack)).disposed(by: rx.disposeBag)
        input.generationOptionsClick.emit(with: self) { $0.router.trigger(.generationOptions(sender: $1)) }.disposed(by: rx.disposeBag)
        input.saveClick.withLatestFrom($selectedRuntimeObject.asSignalOnErrorJustComplete()).filterNil()
            .emitOnNext { [weak self] runtimeObject in
                guard let self else { return }
                Task { @MainActor in
                    let savePanel = NSSavePanel()
                    savePanel.allowedContentTypes = [.cHeader]
                    savePanel.nameFieldStringValue = runtimeObject.name
                    let result = await savePanel.begin()
                    guard result == .OK, let url = savePanel.url else { return }
                    Task {
                        do {
                            let semanticString = try await self.appServices.runtimeEngine.semanticString(for: runtimeObject, options: AppDefaults[\.options])
                            try semanticString?.string().write(to: url, atomically: true, encoding: .utf8)
                        } catch {
                            print(error)
                        }
                    }
                }
            }
            .disposed(by: rx.disposeBag)
		
		input.exportAllClick.emitOnNext { [weak self] in
			guard let self else { return }
			Task { @MainActor in
				let openPanel = NSOpenPanel()
				openPanel.canChooseFiles = false
				openPanel.canChooseDirectories = true
				openPanel.allowsMultipleSelection = false
				openPanel.prompt = "Export"
				openPanel.message = "Choose a folder to export all headers"
				let result = await openPanel.begin()
				guard result == .OK, let exportFolderURL = openPanel.url else { return }
				Task {
					do {
						try await self.exportAllInterfaces(to: exportFolderURL)
						#if canImport(AppKit)
						NSWorkspace.shared.activateFileViewerSelecting([exportFolderURL])
						#endif
					} catch {
						print(error)
						self.errorRelay.accept(error)
					}
				}
			}
		}.disposed(by: rx.disposeBag)
        input.switchSource.emit(with: self) {
            $0.router.trigger(.main($0.runtimeEngineManager.runtimeEngines[$1]))
            $0.selectedRuntimeSourceIndex.accept($1)
        }.disposed(by: rx.disposeBag)

        let sharingServiceItems = completeTransition?.map { [weak self] router -> [Any] in
            guard let self else { return [] }
            switch router {
            case let .selectedObject(runtimeObjectType):
                let item = NSItemProvider()
                item.registerDataRepresentation(forTypeIdentifier: UTType.cHeader.identifier, visibility: .all) { completion in
                    Task {
                        do {
                            let semanticString = try await self.appServices.runtimeEngine.semanticString(for: runtimeObjectType, options: AppDefaults[\.options])
                            completion(semanticString?.string().data(using: .utf8), nil)
                        } catch {
                            completion(nil, error)
                        }
                    }
                    return nil
                }
                if #available(macOS 13.0, *) {
                    let icon = NSWorkspace.shared.icon(for: .cHeader)
                    let previewItem = NSPreviewRepresentingActivityItem(item: item, title: runtimeObjectType.name + ".h", image: nil, icon: icon)
                    return [previewItem]
                } else {
                    return [item]
                }
            default:
                return []
            }
        }

        return Output(
            sharingServiceItems: sharingServiceItems ?? .empty(),
            isSavable: $selectedRuntimeObject.asDriver().map { $0 != nil },
            isSidebarBackHidden: completeTransition?.map {
                if case .clickedNode = $0 { false } else if case .selectedObject = $0 { false } else { true }
            }.asDriver(onErrorJustReturn: true) ?? .empty(),
            runtimeSources: runtimeEngineManager.rx.runtimeEngines.map { $0.map(\.source) },
            selectedRuntimeSourceIndex: selectedRuntimeSourceIndex.asDriver()
        )
    }
}

	private extension MainViewModel {
		func exportAllInterfaces(to folderURL: URL) async throws {
			let fileManager = FileManager.default
			try fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
			
			// Group by image for better organization
			let imageNodes = appServices.runtimeEngine.imageNodes
			let options = AppDefaults[\.options]
			
			// Build a set of all classes from image listing plus full classList as fallback
			var classesByImage: [String: [String]] = [:]
			for image in appServices.runtimeEngine.imageList {
				let classes = (try? await appServices.runtimeEngine.classNamesIn(image: image)) ?? []
				classesByImage[image] = classes
			}
			// Ensure any class not found in mapping still exported under "Others"
			let allClasses = Set(appServices.runtimeEngine.classList)
			let collected = Set(classesByImage.values.flatMap { $0 })
			let remaining = allClasses.subtracting(collected)
			if !remaining.isEmpty {
				classesByImage["Others"] = (classesByImage["Others"] ?? []) + Array(remaining).sorted()
			}
			
			// Create folders for each image node in a shallow manner
			for (imagePath, classNames) in classesByImage {
				let imageFolderName = sanitizedFileComponent(URL(fileURLWithPath: imagePath).lastPathComponent)
				let imageFolderURL = folderURL.appendingPathComponent(imageFolderName, isDirectory: true)
				try fileManager.createDirectory(at: imageFolderURL, withIntermediateDirectories: true)
				for className in classNames.sorted() {
					let runtimeObject: RuntimeObjectType = .class(named: className)
					do {
						if let semantic = try await appServices.runtimeEngine.semanticString(for: runtimeObject, options: options) {
							let text = semantic.string()
							let fileURL = uniqueFileURL(base: imageFolderURL, name: className, ext: "h")
							try text.write(to: fileURL, atomically: true, encoding: .utf8)
						}
					} catch {
						// continue on individual failures
						print("Export failed for \(className): \(error)")
					}
				}
			}
			
			// Export protocols grouped under a single folder
			let protocolsFolderURL = folderURL.appendingPathComponent("Protocols", isDirectory: true)
			try fileManager.createDirectory(at: protocolsFolderURL, withIntermediateDirectories: true)
			for protoName in appServices.runtimeEngine.protocolList.sorted() {
				let runtimeObject: RuntimeObjectType = .protocol(named: protoName)
				do {
					if let semantic = try await appServices.runtimeEngine.semanticString(for: runtimeObject, options: options) {
						let text = semantic.string()
						let fileURL = uniqueFileURL(base: protocolsFolderURL, name: protoName, ext: "h")
						try text.write(to: fileURL, atomically: true, encoding: .utf8)
					}
				} catch {
					print("Export failed for protocol \(protoName): \(error)")
				}
			}
		}
		
		func sanitizedFileComponent(_ name: String) -> String {
			let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
			let replaced = name.components(separatedBy: invalid).joined(separator: "_")
			return replaced.isEmpty ? "_" : replaced
		}
		
		func uniqueFileURL(base: URL, name: String, ext: String) -> URL {
			let fm = FileManager.default
			var candidate = base.appendingPathComponent(sanitizedFileComponent(name)).appendingPathExtension(ext)
			var idx = 1
			while fm.fileExists(atPath: candidate.path) {
				candidate = base.appendingPathComponent(sanitizedFileComponent("\(name)_\(idx)")).appendingPathExtension(ext)
				idx += 1
			}
			return candidate
		}
	}
