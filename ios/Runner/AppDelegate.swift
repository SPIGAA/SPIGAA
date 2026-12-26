import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let widgetAppGroupPrefix = "group.spigaa.spigaa"

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WidgetAppGroupResolver") else {
      return
    }
    let channel = FlutterMethodChannel(
      name: "spigaa/widget_app_group",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "getAppGroupId" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let groupId = self?.resolvedWidgetAppGroupId() else {
        result(FlutterError(
          code: "widget_app_group_unavailable",
          message: "No matching App Group entitlement is present.",
          details: nil
        ))
        return
      }
      result(groupId)
    }

    let backupExclusionChannel = FlutterMethodChannel(
      name: "spigaa/cache_backup_exclusion",
      binaryMessenger: registrar.messenger()
    )
    backupExclusionChannel.setMethodCallHandler { call, result in
      guard call.method == "excludeFromBackup",
            let arguments = call.arguments as? [String: Any],
            let paths = arguments["paths"] as? [String] else {
        result(FlutterMethodNotImplemented)
        return
      }
      for path in paths {
        if !FileManager.default.fileExists(atPath: path) {
          continue
        }
        var url = URL(fileURLWithPath: path)
        do {
          var values = URLResourceValues()
          values.isExcludedFromBackup = true
          try url.setResourceValues(values)
        } catch {
          result(FlutterError(
            code: "backup_exclusion_failed",
            message: "Could not exclude cache data from device backup.",
            details: nil
          ))
          return
        }
      }
      result(true)
    }

    let mediaChannel = FlutterMethodChannel(
      name: "spigaa/task_media",
      binaryMessenger: registrar.messenger()
    )
    mediaChannel.setMethodCallHandler { [weak self] call, flutterResult in
      guard call.method == "convertSelectedTaskMedia",
            let arguments = call.arguments as? [String: Any],
            let path = arguments["path"] as? String,
            let format = arguments["format"] as? String else {
        flutterResult(FlutterMethodNotImplemented)
        return
      }
      self?.convertSelectedTaskMedia(path: path, format: format) { conversion in
        DispatchQueue.main.async {
          switch conversion {
          case .success(let outputPath):
            flutterResult(outputPath)
          case .failure(let error):
            flutterResult(FlutterError(
              code: "task_media_conversion_failed",
              message: error.localizedDescription,
              details: nil
            ))
          }
        }
      }
    }
  }

  private func resolvedWidgetAppGroupId() -> String? {
    guard let executableURL = Bundle.main.executableURL else {
      return nil
    }
    return WidgetAppGroupResolver.resolve(prefix: widgetAppGroupPrefix, executableURL: executableURL)
  }

  private func convertSelectedTaskMedia(
    path: String,
    format: String,
    completion: @escaping (Result<String, Error>) -> Void
  ) {
    let sourceURL = URL(fileURLWithPath: path)
    let outputURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("task-media-\(UUID().uuidString)")
      .appendingPathExtension(format)

    if format == "png" {
      guard let image = UIImage(contentsOfFile: sourceURL.path),
            let pngData = image.pngData() else {
        completion(.failure(NSError(domain: "TaskMediaConversion", code: 1)))
        return
      }
      do {
        try pngData.write(to: outputURL, options: .atomic)
        completion(.success(outputURL.path))
      } catch {
        completion(.failure(error))
      }
      return
    }

    let asset = AVURLAsset(url: sourceURL)
    let presets = [
      AVAssetExportPresetHighestQuality,
      AVAssetExportPreset1280x720,
      AVAssetExportPresetMediumQuality,
      AVAssetExportPresetLowQuality,
    ]
    guard format == "mp4",
          let exporter = presets.lazy
            .compactMap({ AVAssetExportSession(asset: asset, presetName: $0) })
            .first(where: { $0.supportedFileTypes.contains(.mp4) }) else {
      completion(.failure(NSError(domain: "TaskMediaConversion", code: 2)))
      return
    }

    exporter.outputURL = outputURL
    exporter.outputFileType = .mp4
    exporter.shouldOptimizeForNetworkUse = true
    exporter.exportAsynchronously {
      switch exporter.status {
      case .completed:
        completion(.success(outputURL.path))
      case .failed, .cancelled:
        completion(.failure(exporter.error ?? NSError(domain: "TaskMediaConversion", code: 3)))
      default:
        completion(.failure(NSError(domain: "TaskMediaConversion", code: 4)))
      }
    }
  }
}
