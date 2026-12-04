#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint compression_gun.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'compression_gun'
  s.version          = '0.0.1'
  s.summary          = 'Fast native image compression plugin for Flutter.'
  s.description      = <<-DESC
A Flutter plugin for fast native image compression with configurable quality and max dimensions.
                       DESC
  s.homepage         = 'https://github.com/ThakkarKeval/Compression-Gun'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Keval Thakkar' => 'kevalt.uniqual@gmail.com' }

  s.source           = { :path => '.' }
  s.source_files = 'compression_gun/Sources/compression_gun/**/*'

  # If your plugin requires a privacy manifest, for example if it collects user
  # data, update the PrivacyInfo.xcprivacy file to describe your plugin's
  # privacy impact, and then uncomment this line. For more information,
  # see https://developer.apple.com/documentation/bundleresources/privacy_manifest_files
  # s.resource_bundles = {'compression_gun_privacy' => ['compression_gun/Sources/compression_gun/PrivacyInfo.xcprivacy']}

  s.dependency 'FlutterMacOS'

  s.platform = :osx, '12.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.swift_version = '5.0'
end
