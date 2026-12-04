#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint compression_gun.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'compression_gun'
  s.version          = '0.0.1'
  s.summary          = 'Fast native image and video compression plugin for Flutter.'
  s.description      = <<-DESC
A Flutter plugin for fast native image compression and iOS video compression (AVFoundation + FFmpegKit options).
                       DESC
  s.homepage         = 'https://github.com/ThakkarKeval/Compression-Gun'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Keval Thakkar' => 'kevalt.uniqual@gmail.com' }
  s.source           = { :path => '.' }
  s.source_files = 'compression_gun/Sources/compression_gun/**/*'
  s.dependency 'Flutter'
  # Required for VideoCompressor (VideoToolbox) and VideoCompressorX264 (libx264).
  # Note: Upstream arthenica/ffmpeg-kit binaries were retired in 2025; CocoaPods consumers
  # may need to point 'ffmpeg-kit-ios-min-gpl' to a mirror or local podspec in their Podfile.
  s.dependency 'ffmpeg-kit-ios-min-gpl'
  s.platform = :ios, '15.0'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.0'

  # If your plugin requires a privacy manifest, for example if it uses any
  # required reason APIs, update the PrivacyInfo.xcprivacy file to describe your
  # plugin's privacy impact, and then uncomment this line. For more information,
  # see https://developer.apple.com/documentation/bundleresources/privacy_manifest_files
  # s.resource_bundles = {'compression_gun_privacy' => ['compression_gun/Sources/compression_gun/PrivacyInfo.xcprivacy']}
end
