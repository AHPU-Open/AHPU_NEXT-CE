#!/usr/bin/env ruby
# frozen_string_literal: true

# 幂等维护 ios/Runner.xcodeproj：
# 1. 自动注册 ios/Runner/IosNativeBridge.swift 至 Runner Target 的 Compile Sources；
# 2. 自动注册 ios/Runner/AlternateIcons/*.png 至 Runner Target 的 Copy Bundle Resources；
# 3. 锁定 IPHONEOS_DEPLOYMENT_TARGET = 14.0 与 PRODUCT_BUNDLE_IDENTIFIER = com.goesblank.ahpu-next；
# 4. 移除多余 CODE_SIGN_ENTITLEMENTS（避免免费 Apple ID 侧载 Keychain -34018）。
#
# 用法：
#   ruby tools/patch_ios_xcodeproj.rb           # 幂等修补并保存
#   ruby tools/patch_ios_xcodeproj.rb --verify  # CI 严格校验（缺失即返回非零）

require 'pathname'

begin
  require 'xcodeproj'
rescue LoadError => e
  warn "ERROR: Missing Ruby 'xcodeproj' gem (normally bundled with CocoaPods): #{e.message}"
  exit 1
end

VERIFY_ONLY = ARGV.include?('--verify')
ROOT = Pathname.new(__dir__).parent.expand_path
IOS_DIR = ROOT.join('ios')
PROJ_PATH = IOS_DIR.join('Runner.xcodeproj')
RUNNER_DIR = IOS_DIR.join('Runner')
BUNDLE_ID = 'com.goesblank.ahpu-next'
MIN_IOS = '14.0'

unless PROJ_PATH.directory?
  warn "ERROR: Xcode project not found: #{PROJ_PATH}"
  exit 1
end

project = Xcodeproj::Project.open(PROJ_PATH.to_s)
runner_target = project.targets.find { |t| t.name == 'Runner' }
unless runner_target
  warn 'ERROR: Runner target not found in Runner.xcodeproj'
  exit 1
end

runner_group = project.main_group.children.find { |g| g.display_name == 'Runner' }
unless runner_group
  warn 'ERROR: Runner group not found in Runner.xcodeproj'
  exit 1
end

errors = []
changes = []

# 1) Build settings: iOS deployment target, Bundle ID, no stray entitlements
project.build_configurations.each do |cfg|
  if cfg.build_settings['IPHONEOS_DEPLOYMENT_TARGET'].to_s != MIN_IOS
    if VERIFY_ONLY
      errors << "Project config #{cfg.name} IPHONEOS_DEPLOYMENT_TARGET != #{MIN_IOS}"
    else
      cfg.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = MIN_IOS
      changes << "Set project #{cfg.name} IPHONEOS_DEPLOYMENT_TARGET=#{MIN_IOS}"
    end
  end
end

runner_target.build_configurations.each do |cfg|
  if cfg.build_settings['IPHONEOS_DEPLOYMENT_TARGET'].to_s != MIN_IOS
    if VERIFY_ONLY
      errors << "Runner #{cfg.name} IPHONEOS_DEPLOYMENT_TARGET != #{MIN_IOS}"
    else
      cfg.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = MIN_IOS
      changes << "Set Runner #{cfg.name} IPHONEOS_DEPLOYMENT_TARGET=#{MIN_IOS}"
    end
  end

  if cfg.build_settings['PRODUCT_BUNDLE_IDENTIFIER'].to_s != BUNDLE_ID
    if VERIFY_ONLY
      errors << "Runner #{cfg.name} PRODUCT_BUNDLE_IDENTIFIER != #{BUNDLE_ID} (got #{cfg.build_settings['PRODUCT_BUNDLE_IDENTIFIER'].inspect})"
    else
      cfg.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = BUNDLE_ID
      changes << "Set Runner #{cfg.name} PRODUCT_BUNDLE_IDENTIFIER=#{BUNDLE_ID}"
    end
  end

  ent = cfg.build_settings['CODE_SIGN_ENTITLEMENTS'].to_s.strip
  unless ent.empty?
    if VERIFY_ONLY
      errors << "Runner #{cfg.name} unexpectedly sets CODE_SIGN_ENTITLEMENTS=#{ent} (risk of sideload Keychain -34018)"
    else
      cfg.build_settings.delete('CODE_SIGN_ENTITLEMENTS')
      changes << "Cleared Runner #{cfg.name} CODE_SIGN_ENTITLEMENTS"
    end
  end
end

# 同步修正 RunnerTests Bundle ID（若存在）
tests_target = project.targets.find { |t| t.name == 'RunnerTests' }
if tests_target
  tests_target.build_configurations.each do |cfg|
    expected = "#{BUNDLE_ID}.RunnerTests"
    if cfg.build_settings['PRODUCT_BUNDLE_IDENTIFIER'].to_s != expected && !VERIFY_ONLY
      cfg.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = expected
      changes << "Set RunnerTests #{cfg.name} PRODUCT_BUNDLE_IDENTIFIER=#{expected}"
    end
  end
end

# 2) Register IosNativeBridge.swift in Compile Sources if present on disk
bridge_file = RUNNER_DIR.join('IosNativeBridge.swift')
if bridge_file.file?
  source_phase = runner_target.source_build_phase
  existing_ref = runner_group.files.find { |f| f.path == 'IosNativeBridge.swift' || f.real_path == bridge_file }
  in_compile = source_phase.files.any? do |bf|
    bf.file_ref && (bf.file_ref.path == 'IosNativeBridge.swift' || bf.file_ref.real_path == bridge_file)
  end

  if VERIFY_ONLY
    errors << 'IosNativeBridge.swift exists on disk but is NOT in Runner Compile Sources!' unless in_compile
  else
    file_ref = existing_ref || runner_group.new_file('IosNativeBridge.swift')
    unless in_compile
      source_phase.add_file_reference(file_ref, true)
      changes << 'Added IosNativeBridge.swift to Runner Compile Sources'
    end
  end
end

# 3) Register AlternateIcons/*.png in Copy Bundle Resources if present on disk
alt_dir = RUNNER_DIR.join('AlternateIcons')
if alt_dir.directory?
  pngs = Dir.glob(alt_dir.join('*.png').to_s).sort.map { |p| Pathname.new(p) }
  unless pngs.empty?
    resources_phase = runner_target.resources_build_phase
    alt_group = runner_group.children.find { |g| g.isa == 'PBXGroup' && g.display_name == 'AlternateIcons' }
    if !alt_group && !VERIFY_ONLY
      alt_group = runner_group.new_group('AlternateIcons', 'AlternateIcons')
      changes << 'Created Runner/AlternateIcons PBXGroup'
    end

    pngs.each do |png|
      fname = png.basename.to_s
      in_resources = resources_phase.files.any? do |bf|
        next false unless bf.file_ref

        bf.file_ref.path == fname || bf.file_ref.real_path == png
      end

      if VERIFY_ONLY
        errors << "Alternate icon #{fname} exists on disk but is NOT in Runner Copy Bundle Resources!" unless in_resources
      else
        file_ref = alt_group.files.find { |f| f.path == fname || f.real_path == png } || alt_group.new_file(fname)
        unless in_resources
          resources_phase.add_file_reference(file_ref, true)
          changes << "Added AlternateIcons/#{fname} to Copy Bundle Resources"
        end
      end
    end
  end
end

if VERIFY_ONLY
  if errors.empty?
    puts 'OK: ios/Runner.xcodeproj verification passed.'
    exit 0
  else
    errors.each { |err| warn "VERIFY FAIL: #{err}" }
    exit 1
  end
else
  if changes.empty?
    puts 'OK: ios/Runner.xcodeproj already up to date.'
  else
    project.save
    changes.each { |c| puts "PATCHED: #{c}" }
    puts 'OK: Saved ios/Runner.xcodeproj.'
  end
end
