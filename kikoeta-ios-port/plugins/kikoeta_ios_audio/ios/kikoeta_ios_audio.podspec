Pod::Spec.new do |s|
  s.name             = 'kikoeta_ios_audio'
  s.version          = '0.1.0'
  s.summary          = 'Kikoeta iOS audio session and Now Playing bridge.'
  s.description      = <<-DESC
后台音频会话、锁屏信息与控制中心遥控、耳机拔出与来电中断处理。
                       DESC
  s.homepage         = 'https://github.com/chenflxs/kikoeta'
  s.license          = { :type => 'MIT' }
  s.author           = { 'local' => 'local@localhost' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform         = :ios, '13.0'
  s.frameworks       = 'AVFoundation', 'MediaPlayer'
  s.swift_version    = '5.0'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386'
  }
end
