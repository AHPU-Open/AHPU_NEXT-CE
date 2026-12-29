#!/usr/bin/env ruby
# frozen_string_literal: true

# 幂等维护 ios/Runner.xcodeproj：
# 1. 自动注册 ios/Runner/IosNativeBridge.swift、IosLiveActivityController.swift 及
#    ios/Shared/AhpuLiveAttributes.swift 至 Runner Compile Sources；
# 2. 自动注册 ios/Runner/AlternateIcons/*.png 至 Runner Copy Bundle Resources；
# 3. 当 ios/AhpuWidgetExtension/ 存在时，自动创建/维护 AhpuWidgetExtension.appex 扩展目标
#    （承载 WidgetKit 桌面小组件 + ActivityKit 灵动岛），绑定 Flutter xcconfig、
#    App Groups entitlements（严禁 keychain-access-groups），并将 Embed App Extensions
#    插入在 Thin Binary 之前，彻底规避 Xcode "Cycle inside Runner" 报错；
# 4. 锁定 IPHONEOS_DEPLOYMENT_TARGET = 15.0 与 PRODUCT_BUNDLE_IDENTIFIER = com.goesblank.ahpu-next。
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
SHARED_DIR = IOS_DIR.join('Shared')
WIDGET_DIR = IOS_DIR.join('AhpuWidgetExtension')
BUNDLE_ID = (ENV['IOS_BUNDLE_ID'] && !ENV['IOS_BUNDLE_ID'].strip.empty?) ? ENV['IOS_BUNDLE_ID'].strip : 'com.goesblank.ahpu-next'
APP_GROUP_ID = (ENV['IOS_APP_GROUP'] && !ENV['IOS_APP_GROUP'].strip.empty?) ? ENV['IOS_APP_GROUP'].strip : 'group.com.goesblank.ahpu-next'
DISPLAY_NAME = (ENV['IOS_DISPLAY_NAME'] && !ENV['IOS_DISPLAY_NAME'].strip.empty?) ? ENV['IOS_DISPLAY_NAME'].strip : 'AHPU Next'
URL_SCHEME = (ENV['IOS_URL_SCHEME'] && !ENV['IOS_URL_SCHEME'].strip.empty?) ? ENV['IOS_URL_SCHEME'].strip : (BUNDLE_ID.end_with?('.ce') ? 'ahpunext-ce' : 'ahpunext')
THEME_UTI = "#{BUNDLE_ID}.theme"
WIDGET_TARGET_NAME = 'AhpuWidgetExtension'
WIDGET_BUNDLE_ID = "#{BUNDLE_ID}.#{WIDGET_TARGET_NAME}"
MIN_IOS = '15.0'

# 结构化同步 Info.plist / entitlements（幂等、XML 安全，彻底支持官方版与 CE 社区版同机共存）
def sync_plist_field(path, errors, changes, label)
  return unless path.file?

  plist = Xcodeproj::Plist.read_from_path(path.to_s)
  changed = yield(plist)
  return unless changed

  if VERIFY_ONLY
    errors << "#{path.relative_path_from(ROOT)}: #{label} does not match expected edition settings"
  else
    Xcodeproj::Plist.write_to_path(plist, path.to_s)
    changes << "Updated #{label} in #{path.relative_path_from(ROOT)}"
  end
end

def sync_ios_edition_files(errors, changes)
  [
    RUNNER_DIR.join('Runner.entitlements'),
    WIDGET_DIR.join('AhpuWidgetExtension.entitlements'),
  ].each do |ent_path|
    sync_plist_field(ent_path, errors, changes, "application-groups=#{APP_GROUP_ID}") do |plist|
      if plist.key?('keychain-access-groups')
        errors << "#{ent_path.basename} MUST NOT contain keychain-access-groups (sideload -34018 hazard)"
      end
      expected = [APP_GROUP_ID]
      if plist['com.apple.security.application-groups'] != expected
        plist['com.apple.security.application-groups'] = expected
        true
      else
        false
      end
    end
  end

  runner_plist = RUNNER_DIR.join('Info.plist')
  sync_plist_field(runner_plist, errors, changes, "edition metadata (#{DISPLAY_NAME} / #{APP_GROUP_ID} / #{URL_SCHEME})") do |plist|
    dirty = false
    if plist['ALTAppGroups'] != [APP_GROUP_ID]
      plist['ALTAppGroups'] = [APP_GROUP_ID]
      dirty = true
    end
    if plist['CFBundleDisplayName'] != DISPLAY_NAME
      plist['CFBundleDisplayName'] = DISPLAY_NAME
      dirty = true
    end
    if plist['CFBundleURLTypes'].is_a?(Array) && plist['CFBundleURLTypes'].first.is_a?(Hash)
      first_url = plist['CFBundleURLTypes'].first
      if first_url['CFBundleURLName'] != BUNDLE_ID || first_url['CFBundleURLSchemes'] != [URL_SCHEME]
        first_url['CFBundleURLName'] = BUNDLE_ID
        first_url['CFBundleURLSchemes'] = [URL_SCHEME]
        dirty = true
      end
    end
    theme_label = "#{DISPLAY_NAME} 皮肤包"
    if plist['CFBundleDocumentTypes'].is_a?(Array) && plist['CFBundleDocumentTypes'].first.is_a?(Hash)
      doc = plist['CFBundleDocumentTypes'].first
      if doc['CFBundleTypeName'] != theme_label || doc['LSItemContentTypes'] != [THEME_UTI]
        doc['CFBundleTypeName'] = theme_label
        doc['LSItemContentTypes'] = [THEME_UTI]
        dirty = true
      end
    end
    if plist['UTExportedTypeDeclarations'].is_a?(Array) && plist['UTExportedTypeDeclarations'].first.is_a?(Hash)
      uti = plist['UTExportedTypeDeclarations'].first
      if uti['UTTypeDescription'] != theme_label || uti['UTTypeIdentifier'] != THEME_UTI
        uti['UTTypeDescription'] = theme_label
        uti['UTTypeIdentifier'] = THEME_UTI
        dirty = true
      end
    end
    dirty
  end

  widget_plist = WIDGET_DIR.join('Info.plist')
  widget_display = "#{DISPLAY_NAME} 小组件"
  sync_plist_field(widget_plist, errors, changes, "widget edition metadata (#{widget_display} / #{APP_GROUP_ID})") do |plist|
    dirty = false
    if plist['ALTAppGroups'] != [APP_GROUP_ID]
      plist['ALTAppGroups'] = [APP_GROUP_ID]
      dirty = true
    end
    if plist['CFBundleDisplayName'] != widget_display
      plist['CFBundleDisplayName'] = widget_display
      dirty = true
    end
    dirty
  end
end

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
sync_ios_edition_files(errors, changes)

def ensure_group(parent, name, path)
  existing = parent.children.find { |g| g.isa == 'PBXGroup' && g.display_name == name }
  return existing if existing

  parent.new_group(name, path)
end

def ensure_source_in_target(group, target, filename, full_path, errors, changes, label)
  unless full_path.file?
    errors << "#{label}: required source file #{filename} is missing on disk (#{full_path})" if VERIFY_ONLY
    return
  end

  source_phase = target.source_build_phase
  in_compile = source_phase.files.any? do |bf|
    bf.file_ref && (bf.file_ref.path == filename || bf.file_ref.real_path == full_path)
  end

  if VERIFY_ONLY
    errors << "#{label}: #{filename} exists on disk but is NOT in #{target.name} Compile Sources!" unless in_compile
  else
    existing_ref = group.files.find { |f| f.path == filename || f.real_path == full_path }
    file_ref = existing_ref || group.new_file(filename)
    unless in_compile
      source_phase.add_file_reference(file_ref, true)
      changes << "Added #{filename} to #{target.name} Compile Sources"
    end
  end
end

# 1) Project-level build settings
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

# 2) Runner target build settings
has_widget_ext = WIDGET_DIR.directory? && WIDGET_DIR.join('Info.plist').file?
runner_ent_file = RUNNER_DIR.join('Runner.entitlements')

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
      errors << "Runner #{cfg.name} PRODUCT_BUNDLE_IDENTIFIER != #{BUNDLE_ID}"
    else
      cfg.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = BUNDLE_ID
      changes << "Set Runner #{cfg.name} PRODUCT_BUNDLE_IDENTIFIER=#{BUNDLE_ID}"
    end
  end

  if has_widget_ext && runner_ent_file.file?
    expected_ent = 'Runner/Runner.entitlements'
    if cfg.build_settings['CODE_SIGN_ENTITLEMENTS'].to_s != expected_ent
      if VERIFY_ONLY
        errors << "Runner #{cfg.name} CODE_SIGN_ENTITLEMENTS != #{expected_ent}"
      else
        cfg.build_settings['CODE_SIGN_ENTITLEMENTS'] = expected_ent
        changes << "Set Runner #{cfg.name} CODE_SIGN_ENTITLEMENTS=#{expected_ent}"
      end
    end
    # 校验 Runner.entitlements 绝对不包含 keychain-access-groups（防侧载 -34018）
    if runner_ent_file.read.include?('keychain-access-groups')
      errors << 'Runner.entitlements MUST NOT contain keychain-access-groups (sideload -34018 hazard)'
    end
  end
end

# 同步修正并校验 RunnerTests Bundle ID
tests_target = project.targets.find { |t| t.name == 'RunnerTests' }
if tests_target
  tests_target.build_configurations.each do |cfg|
    expected = "#{BUNDLE_ID}.RunnerTests"
    if cfg.build_settings['PRODUCT_BUNDLE_IDENTIFIER'].to_s != expected
      if VERIFY_ONLY
        errors << "RunnerTests #{cfg.name} PRODUCT_BUNDLE_IDENTIFIER != #{expected}"
      else
        cfg.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = expected
        changes << "Set RunnerTests #{cfg.name} PRODUCT_BUNDLE_IDENTIFIER=#{expected}"
      end
    end
  end
end

# 3) Register Runner Swift sources & Shared Swift models
ensure_source_in_target(
  runner_group,
  runner_target,
  'IosNativeBridge.swift',
  RUNNER_DIR.join('IosNativeBridge.swift'),
  errors,
  changes,
  'Runner'
)
ensure_source_in_target(
  runner_group,
  runner_target,
  'IosLiveActivityController.swift',
  RUNNER_DIR.join('IosLiveActivityController.swift'),
  errors,
  changes,
  'Runner'
)

shared_group = nil
if SHARED_DIR.directory?
  shared_group = project.main_group.children.find { |g| g.isa == 'PBXGroup' && g.display_name == 'Shared' }
  if !shared_group && !VERIFY_ONLY
    shared_group = ensure_group(project.main_group, 'Shared', 'Shared')
    changes << 'Created Shared PBXGroup'
  end
  if shared_group
    ensure_source_in_target(
      shared_group,
      runner_target,
      'AhpuLiveAttributes.swift',
      SHARED_DIR.join('AhpuLiveAttributes.swift'),
      errors,
      changes,
      'Runner'
    )
  elsif VERIFY_ONLY && SHARED_DIR.join('AhpuLiveAttributes.swift').file?
    errors << 'Shared PBXGroup missing for AhpuLiveAttributes.swift'
  end
end

# 4) Register AlternateIcons/*.png in Runner Copy Bundle Resources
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

# 5) Register & configure AhpuWidgetExtension.appex target (WidgetKit + ActivityKit)
if has_widget_ext
  widget_target = project.targets.find { |t| t.name == WIDGET_TARGET_NAME }
  if !widget_target
    if VERIFY_ONLY
      errors << "Target #{WIDGET_TARGET_NAME} is missing from Runner.xcodeproj!"
    else
      widget_target = project.new_target(:app_extension, WIDGET_TARGET_NAME, :ios, MIN_IOS)
      changes << "Created #{WIDGET_TARGET_NAME} (:app_extension) target"
    end
  end

  if widget_target
    # 确保 Profile 配置存在，并与 Runner 同步 Flutter xcconfig（使 $(FLUTTER_BUILD_NAME)/$(FLUTTER_BUILD_NUMBER) 生效）
    runner_cfg_by_name = runner_target.build_configurations.each_with_object({}) { |c, h| h[c.name] = c }

    %w[Debug Release Profile].each do |cfg_name|
      wcfg = widget_target.build_configurations.find { |c| c.name == cfg_name }
      if !wcfg && !VERIFY_ONLY
        template = widget_target.build_configurations.find { |c| c.name == 'Release' } || widget_target.build_configurations.first
        wcfg = project.new(Xcodeproj::Project::Object::XCBuildConfiguration)
        wcfg.name = cfg_name
        wcfg.build_settings = template ? template.build_settings.dup : {}
        widget_target.build_configuration_list.build_configurations << wcfg
        changes << "Added #{cfg_name} configuration to #{WIDGET_TARGET_NAME}"
      end
      next unless wcfg

      runner_cfg = runner_cfg_by_name[cfg_name]
      expected_xcconfig = runner_cfg&.base_configuration_reference
      if expected_xcconfig && wcfg.base_configuration_reference != expected_xcconfig
        if VERIFY_ONLY
          errors << "#{WIDGET_TARGET_NAME} #{cfg_name} missing base Flutter xcconfig"
        else
          wcfg.base_configuration_reference = expected_xcconfig
          changes << "Linked #{WIDGET_TARGET_NAME} #{cfg_name} to #{expected_xcconfig.path}"
        end
      end

      desired_settings = {
        'PRODUCT_BUNDLE_IDENTIFIER' => WIDGET_BUNDLE_ID,
        'PRODUCT_NAME' => '$(TARGET_NAME)',
        'INFOPLIST_FILE' => "#{WIDGET_TARGET_NAME}/Info.plist",
        'CODE_SIGN_ENTITLEMENTS' => "#{WIDGET_TARGET_NAME}/#{WIDGET_TARGET_NAME}.entitlements",
        'IPHONEOS_DEPLOYMENT_TARGET' => MIN_IOS,
        'SWIFT_VERSION' => '5.0',
        'TARGETED_DEVICE_FAMILY' => '1,2',
        'SKIP_INSTALL' => 'YES',
        'APPLICATION_EXTENSION_API_ONLY' => 'YES',
        'GENERATE_INFOPLIST_FILE' => 'NO',
        'LD_RUNPATH_SEARCH_PATHS' => ['$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks'],
        'CODE_SIGN_STYLE' => 'Automatic',
      }

      desired_settings.each do |k, v|
        cur = wcfg.build_settings[k]
        matches = if v.is_a?(Array)
                    Array(cur).flat_map { |s| s.to_s.split(' ') } == v
                  else
                    cur.to_s == v
                  end
        unless matches
          if VERIFY_ONLY
            errors << "#{WIDGET_TARGET_NAME} #{cfg_name} #{k} != #{v.inspect} (got #{cur.inspect})"
          else
            wcfg.build_settings[k] = v
            changes << "Set #{WIDGET_TARGET_NAME} #{cfg_name} #{k}=#{v.inspect}"
          end
        end
      end
    end

    # 校验扩展 entitlements 不含 keychain-access-groups
    w_ent_file = WIDGET_DIR.join("#{WIDGET_TARGET_NAME}.entitlements")
    if w_ent_file.file? && w_ent_file.read.include?('keychain-access-groups')
      errors << "#{WIDGET_TARGET_NAME}.entitlements MUST NOT contain keychain-access-groups"
    end

    # 注册 Widget Extension Swift 源文件与共享文件
    widget_group = project.main_group.children.find { |g| g.isa == 'PBXGroup' && g.display_name == WIDGET_TARGET_NAME }
    if !widget_group && !VERIFY_ONLY
      widget_group = ensure_group(project.main_group, WIDGET_TARGET_NAME, WIDGET_TARGET_NAME)
      changes << "Created #{WIDGET_TARGET_NAME} PBXGroup"
    end

    if widget_group
      Dir.glob(WIDGET_DIR.join('*.swift').to_s).sort.each do |swift_path|
        p = Pathname.new(swift_path)
        ensure_source_in_target(widget_group, widget_target, p.basename.to_s, p, errors, changes, WIDGET_TARGET_NAME)
      end
    end

    if shared_group
      ensure_source_in_target(
        shared_group,
        widget_target,
        'AhpuLiveAttributes.swift',
        SHARED_DIR.join('AhpuLiveAttributes.swift'),
        errors,
        changes,
        WIDGET_TARGET_NAME
      )
    end

    # 确保 Runner 依赖 AhpuWidgetExtension
    has_dep = runner_target.dependencies.any? { |d| d.target == widget_target }
    unless has_dep
      if VERIFY_ONLY
        errors << "Runner target is missing dependency on #{WIDGET_TARGET_NAME}"
      else
        runner_target.add_dependency(widget_target)
        changes << "Added #{WIDGET_TARGET_NAME} dependency to Runner"
      end
    end

    # 确保 Embed App Extensions Copy Files 阶段存在且位于 Thin Binary 之前（避免 Xcode 构建环）
    embed_phase = runner_target.build_phases.find do |ph|
      ph.is_a?(Xcodeproj::Project::Object::PBXCopyFilesBuildPhase) &&
        (ph.name == 'Embed App Extensions' || ph.name == 'Embed Foundation Extensions')
    end

    if !embed_phase
      if VERIFY_ONLY
        errors << 'Runner target is missing Embed App Extensions build phase'
      else
        embed_phase = project.new(Xcodeproj::Project::Object::PBXCopyFilesBuildPhase)
        embed_phase.name = 'Embed App Extensions'
        embed_phase.symbol_dst_subfolder_spec = :plug_ins
        thin_idx = runner_target.build_phases.index do |ph|
          ph.is_a?(Xcodeproj::Project::Object::PBXShellScriptBuildPhase) && ph.name == 'Thin Binary'
        end
        if thin_idx
          runner_target.build_phases.insert(thin_idx, embed_phase)
        else
          runner_target.build_phases << embed_phase
        end
        changes << 'Created Embed App Extensions build phase before Thin Binary'
      end
    else
      thin_idx = runner_target.build_phases.index do |ph|
        ph.is_a?(Xcodeproj::Project::Object::PBXShellScriptBuildPhase) && ph.name == 'Thin Binary'
      end
      embed_idx = runner_target.build_phases.index(embed_phase)
      if thin_idx && embed_idx && embed_idx > thin_idx
        if VERIFY_ONLY
          errors << 'Embed App Extensions phase is positioned AFTER Thin Binary (Xcode cycle risk)'
        else
          runner_target.build_phases.delete(embed_phase)
          runner_target.build_phases.insert(thin_idx, embed_phase)
          changes << 'Reordered Embed App Extensions before Thin Binary'
        end
      end
    end

    if embed_phase
      prod_ref = widget_target.product_reference
      already_embedded = embed_phase.files.any? { |bf| bf.file_ref == prod_ref }
      unless already_embedded
        if VERIFY_ONLY
          errors << "#{WIDGET_TARGET_NAME}.appex is NOT embedded in Runner Embed App Extensions phase"
        else
          bf = embed_phase.add_file_reference(prod_ref, true)
          bf.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
          changes << "Embedded #{WIDGET_TARGET_NAME}.appex into Runner PlugIns"
        end
      end
    end
  end
end

if VERIFY_ONLY
  if errors.empty?
    puts 'OK: ios/Runner.xcodeproj verification passed (Runner + AhpuWidgetExtension + AlternateIcons).'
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
