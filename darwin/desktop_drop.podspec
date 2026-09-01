#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint desktop_drop.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'desktop_drop'
  s.version          = '0.0.1'
  s.summary          = 'A new flutter plugin project.'
  s.description      = <<-DESC
A new flutter plugin project.
                       DESC
  s.homepage         = 'http://example.com'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Your Company' => 'email@example.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'desktop_drop/Sources/desktop_drop/**/*.{h,m,swift}'
  s.resource_bundles = {'desktop_drop_privacy' => ['desktop_drop/Sources/desktop_drop/PrivacyInfo.xcprivacy']}

  # iOS and macOS share this source tree; the implementations are selected with
  # `#if os(...)` in DesktopDropPlugin+iOS.swift / DesktopDropPlugin+macOS.swift.
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '10.13'

  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'

  # Flutter.framework does not contain a i386 slice.
  s.ios.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.osx.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }

  s.swift_version = '5.0'
end
