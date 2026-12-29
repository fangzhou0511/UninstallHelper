import Foundation

/// Identity metadata is display-only. File selection and verification always use
/// the original identifier, including its case, never a translated title.
struct RemnantName: Sendable {
    let title: String
    let detail: String
    let symbol: String
    let brand: String?
    let recognized: Bool
    let component: Bool
    let shared: Bool
    let source: String
    let png: Data?
    let keywords: String

    func advice(_ app:AppTarget, _ evidence:RemnantEvidence?) -> RemnantAdvice {
        RemnantAdvice.assess(app,evidence:evidence,recognized:recognized,component:component,shared:shared)
    }
}

enum RemnantNames {
    private enum Role { case app, helper, shared }
    private struct Entry {
        let title: String
        let detail: String
        let brand: String?
        let symbol: String
        let role: Role
        let parent: String?
    }
    // Exact keys are deliberately independent of the paths eligible for removal.
    // Components may borrow a parent's icon, but cannot inherit its safety level.
    private static let directory: [String:Entry] = {
        var result = [String:Entry]()
        func add(_ ids: String,_ name:String,_ detail:String,_ brand:String? = nil,_ symbol:String = "app.fill",
                 _ role:Role = .app,_ parent:String? = nil) {
            let entry = Entry(title:name,detail:detail,brand:brand,symbol:symbol,role:role,parent:parent?.lowercased())
            for id in ids.split(separator:" ") { result[id.lowercased()] = entry }
        }
        add("com.surteesstudios.Bartender com.surteesstudios.Bartender-setapp","Bartender","菜单栏管理",nil,"menubar.rectangle")
        add("com.openai.chat","ChatGPT","AI 聊天助手","openai")
        add("com.openai.codex","Codex","编程助手","openai")
        add("com.openai.chat.RemoteFeatureFlags","ChatGPT · 功能配置","远程功能开关","openai","slider.horizontal.3",.helper,"com.openai.chat")
        add("com.openai.chat.StatsigService","ChatGPT · 实验服务","功能实验组件","openai","gearshape.fill",.helper,"com.openai.chat")
        add("com.anthropic.claudefordesktop","Claude","AI 聊天助手","claude")
        add("com.macpaw.CleanMyMac4","CleanMyMac X","Mac 清理工具","macpaw")
        add("com.macpaw.CleanMyMac5 com.macpaw.CleanMyMac","CleanMyMac","Mac 清理工具","macpaw")
        add("com.macpaw.CleanMyMac4.HealthMonitor","CleanMyMac X · 健康监测","后台监测组件","macpaw","heart.fill",.helper,"com.macpaw.CleanMyMac4")
        add("com.macpaw.CleanMyMac4.Menu","CleanMyMac X · 菜单栏","菜单栏组件","macpaw","menubar.rectangle",.helper,"com.macpaw.CleanMyMac4")
        add("com.macpaw.CleanMyMac2.DisabledLoginItems","CleanMyMac · 登录项记录","已停用的登录项","macpaw","person.crop.circle",.helper)
        add("com.setapp.DesktopClient","Setapp","软件订阅平台","setapp")
        add("com.setapp.DesktopClient.SetappAgent","Setapp · 后台助手","应用管理组件","setapp","gearshape.fill",.helper,"com.setapp.DesktopClient")
        add("com.adobe.Photoshop","Adobe Photoshop","图像编辑","adobephotoshop")
        add("com.adobe.illustrator","Adobe Illustrator","矢量绘图","adobeillustrator")
        add("com.adobe.PremierePro","Adobe Premiere Pro","视频剪辑","adobepremierepro")
        add("com.adobe.acc.AdobeCreativeCloud","Adobe Creative Cloud","创意应用管理","adobecreativecloud")
        add("adobe.com.Adobe-Spaces-Helper","Adobe Spaces · 辅助程序","Adobe 共享组件","adobe","puzzlepiece.extension.fill",.shared)
        add("com.microsoft.teams com.microsoft.teams2","Microsoft Teams","团队聊天与会议",nil,"person.2.fill")
        add("com.microsoft.Word","Microsoft Word","文字处理",nil,"doc.text.fill")
        add("com.microsoft.Excel","Microsoft Excel","电子表格",nil,"tablecells.fill")
        add("com.microsoft.Powerpoint","Microsoft PowerPoint","演示文稿",nil,"rectangle.on.rectangle")
        add("com.microsoft.Outlook","Microsoft Outlook","邮件与日历",nil,"envelope.fill")
        add("com.microsoft.office","Microsoft Office · 共享设置","多款 Office 软件可能共用",nil,"square.grid.2x2.fill",.shared)
        add("com.microsoft.shared","Microsoft · 共享组件","多款微软软件可能共用",nil,"square.grid.2x2.fill",.shared)
        add("com.microsoft.VSCode","Visual Studio Code","代码编辑器",nil,"chevron.left.forwardslash.chevron.right")
        add("com.microsoft.edgemac","Microsoft Edge","网页浏览器",nil,"globe")
        add("com.microsoft.OneDrive","OneDrive","微软云盘",nil,"cloud.fill")
        add("com.google.Chrome","Google Chrome","谷歌浏览器","googlechrome")
        add("com.google.drivefs","Google 云端硬盘","文件同步","googledrive")
        add("com.google.Keystone com.google.Keystone.Agent com.google.SoftwareUpdate","Google · 软件更新","谷歌应用共用的更新服务","google","arrow.triangle.2.circlepath",.shared)
        add("org.chromium.Chromium","Chromium","开源浏览器",nil,"globe")
        add("com.operasoftware.Opera","Opera","网页浏览器","opera")
        add("org.mozilla.firefox","Firefox","火狐浏览器","firefoxbrowser")
        add("org.mozilla.thunderbird","Thunderbird","邮件客户端","thunderbird")
        add("com.brave.Browser","Brave","网页浏览器","brave")
        add("com.tencent.xinWeChat com.tencent.WeChat","微信","微信 Mac 版","wechat")
        add("com.tencent.qq","QQ","腾讯即时通讯","tencentqq")
        add("com.tencent.bugly","腾讯 Bugly · 异常上报","多个应用可能使用的崩溃报告组件",nil,"ladybug.fill",.shared)
        add("com.electron.lark","飞书","团队协作",nil,"paperplane.fill")
        add("com.electron.lark.font_workaround","飞书 · 字体组件","字体兼容设置",nil,"textformat",.helper,"com.electron.lark")
        add("com.sogou.SogouInstaller","搜狗输入法 · 安装程序","输入法安装组件",nil,"keyboard.fill",.helper)
        add("com.sogou.SogouPreference","搜狗输入法 · 偏好设置","可能与当前输入法共用",nil,"keyboard.fill",.shared)
        add("com.netease.nemu-installer","网易 MuMu · 安装程序","安卓模拟器安装组件",nil,"gamecontroller.fill",.helper)
        add("com.netease.163music","网易云音乐","音乐播放器","neteasecloudmusic")
        add("cn.better365.FlyKey","FlyKey","Better365 工具",nil,"keyboard.fill")
        add("com.eusoft.ting.fr","每日法语听力","法语学习",nil,"headphones")
        add("com.eltima.Folx3","Folx","下载管理",nil,"arrow.down.circle.fill")
        add("com.eltima.FolxAgent","Folx · 下载助手","后台下载组件",nil,"arrow.down.circle.fill",.helper,"com.eltima.Folx3")
        add("de.bahoom.HyperDock","HyperDock","程序坞增强",nil,"rectangle.bottomthird.inset.filled")
        add("de.bahoom.HyperDock-Helper","HyperDock · 辅助程序","程序坞后台组件",nil,"rectangle.on.rectangle",.helper,"de.bahoom.HyperDock")
        add("de.bahoom.HyperDock.prefpane","HyperDock · 设置面板","系统设置扩展",nil,"gearshape.fill",.helper,"de.bahoom.HyperDock")
        add("co.smooze.macos","Smooze","鼠标滚动增强",nil,"computermouse.fill")
        add("co.smoozepro.macos","Smooze Pro","鼠标滚动增强",nil,"computermouse.fill")
        add("com.epicgames.EpicGamesLauncher","Epic Games 启动器","游戏商店与游戏库","epicgames")
        add("com.epicgames.EpicGamesModSdk","Epic Games · 模组组件","游戏模组支持库","epicgames","gamecontroller.fill",.shared)
        add("com.epicgames.EpicWebHelper","Epic Games · 网页助手","内置网页组件","epicgames","globe",.helper,"com.epicgames.EpicGamesLauncher")
        add("com.epicgames.UnrealEditor","虚幻引擎编辑器","Unreal Engine 游戏开发","unrealengine")
        add("com.unity3d.UnityEditor","Unity 编辑器","游戏开发","unity")
        add("com.unity3d.UnityEditor5.x","Unity · 编辑器设置","Unity 版本共享配置","unity","gearshape.fill",.shared)
        add("com.unity3d.unityhub","Unity Hub","游戏开发环境管理","unity")
        add("com.unity3d.unityhub.ShipIt","Unity Hub · 更新助手","自动更新组件","unity","arrow.down.circle.fill",.helper,"com.unity3d.unityhub")
        add("com.11bitstudios.frostpunk","冰汽时代","Frostpunk 游戏",nil,"snowflake")
        add("com.valvesoftware.steam","Steam","游戏平台","steam")
        add("com.twitch.global","Twitch","游戏直播","twitch")
        add("com.logi.ghub.installer","罗技 G HUB · 安装程序","游戏外设管理组件","logitechg","gamecontroller.fill",.helper)
        add("com.Logitech.Updater","罗技 · 更新助手","外设软件共用更新服务","logitech","arrow.down.circle.fill",.shared)
        add("com.docker.docker","Docker Desktop","容器开发环境","docker")
        add("com.docker.install","Docker · 安装组件","安装与更新记录","docker","shippingbox.fill",.helper,"com.docker.docker")
        add("org.pgadmin.pgadmin4","pgAdmin 4","PostgreSQL 数据库管理","postgresql")
        add("org.wireshark.Wireshark","Wireshark","网络分析","wireshark")
        add("com.paloaltonetworks.GlobalProtect.settings","GlobalProtect · 设置","企业网络连接配置","paloaltonetworks","lock.fill",.shared)
        add("com.QuickqInstaller","QuickQ · 安装程序","网络工具安装组件",nil,"network",.helper)
        add("org.sparkle-project.Sparkle.Autoupdate","Sparkle · 自动更新","多款 Mac 应用共用",nil,"sparkles",.shared)
        add("org.jcef.jcef.helper.renderer","Java · 网页渲染助手","JCEF 内嵌浏览器组件","openjdk","globe",.shared)
        add("net.java.openjdk.java","OpenJDK · Java 运行环境","可能供多个程序使用","openjdk","terminal.fill",.shared)
        add("org.swift.swiftpm","Swift 软件包管理器","开发工具共享缓存","swift","shippingbox.fill",.shared)
        add("jetbrains.jetprofile.asset","JetBrains · 账户资源","开发工具共享组件","jetbrains","person.crop.circle",.shared)
        add("com.qtproject","Qt · 应用框架","多款应用可能共用","qt","puzzlepiece.extension.fill",.shared)
        add("io.sentry","Sentry · 错误监测","多款软件可能共用的诊断组件","sentry","ladybug.fill",.shared)
        add("com.datadoghq","Datadog · 运行监测","多款软件可能共用的监测组件","datadog","waveform.path.ecg",.shared)
        add("com.hackemist.SDImageCache","SDWebImage · 图片缓存","无法确定使用该组件的软件",nil,"photo.fill",.shared)
        add("com.onevcat.Kingfisher.ImageCache.default","Kingfisher · 图片缓存","无法确定使用该组件的软件",nil,"photo.fill",.shared)
        add("com.plausiblelabs.crashreporter.data com.YourCompany.CrashReportClient","崩溃报告组件","无法确定使用该组件的软件",nil,"ladybug.fill",.shared)
        add("com.installbuilder.appinstaller","InstallBuilder · 安装工具","多款软件可能使用的安装器",nil,"shippingbox.fill",.shared)
        add("com.segment.storage.oai","Segment · 本地存储","数据采集组件，归属待核实",nil,"externaldrive.fill",.shared)
        add("com.xamarin.fontconfig","Xamarin · 字体配置","应用框架共享组件",nil,"textformat",.shared)
        add("org.cups.PrintingPrefs","CUPS · 打印设置","打印系统共享配置",nil,"printer.fill",.shared)
        add("com.tinyspeck.slackmacgap","Slack","团队聊天","slack")
        add("com.hnc.Discord","Discord","语音与聊天","discord")
        add("ru.keepcoder.Telegram org.telegram.desktop","Telegram","即时通讯","telegram")
        add("net.whatsapp.WhatsApp","WhatsApp","即时通讯","whatsapp")
        add("us.zoom.xos","Zoom","视频会议","zoom")
        add("com.spotify.client","Spotify","音乐播放器","spotify")
        add("notion.id","Notion","文档与协作","notion")
        add("md.obsidian","Obsidian","笔记与知识库","obsidian")
        add("com.figma.Desktop","Figma","界面设计","figma")
        add("com.bohemiancoding.sketch3","Sketch","界面设计","sketch")
        add("com.getdropbox.dropbox","Dropbox","文件同步","dropbox")
        add("com.github.GitHubClient","GitHub Desktop","代码版本管理","github")
        add("com.google.android.studio","Android Studio","安卓应用开发","androidstudio")
        add("com.jetbrains.intellij","IntelliJ IDEA","集成开发环境","intellijidea")
        add("com.jetbrains.pycharm","PyCharm","Python 开发环境","pycharm")
        add("com.jetbrains.WebStorm","WebStorm","网页开发环境","webstorm")
        add("com.postmanlabs.mac","Postman","接口调试","postman")
        add("com.sublimetext.4 com.sublimetext.3","Sublime Text","代码编辑器","sublimetext")
        add("com.googlecode.iterm2","iTerm2","终端工具","iterm2")
        add("org.videolan.vlc","VLC","视频播放器","vlcmediaplayer")
        add("org.blenderfoundation.blender","Blender","三维建模","blender")
        add("com.raycast.macos","Raycast","快速启动工具","raycast")
        add("com.runningwithcrayons.Alfred com.runningwithcrayons.Alfred-Preferences","Alfred","快速启动工具","alfred")
        add("com.1password.1password","1Password","密码管理","1password")
        return result
    }()

    static func lookupIDs(_ apps:[AppTarget]) -> Set<String> {
        var ids = Set<String>()
        for app in apps {
            ids.insert(app.bundleID)
            if let parent = directory[app.bundleID.lowercased()]?.parent { ids.insert(parent) }
        }
        return ids
    }

    static func resolve(_ app:AppTarget, badges:[String:LocalAppBadge] = [:]) -> RemnantName {
        let key = app.bundleID.lowercased()
        let entry = directory[key]
        let local = badges[key]
        let parent = entry?.parent.flatMap { badges[$0] }
        let matched = local?.png ?? parent?.png
        let origin = local != nil ? "本机应用或已验证的备份" : "完整应用标识匹配"
        if let entry {
            let isComponent = entry.role != .app
            let title = isComponent ? entry.title : (local?.name ?? entry.title)
            return RemnantName(title:title,detail:entry.detail,symbol:entry.symbol,brand:entry.brand,
                               recognized:true,component:isComponent,shared:entry.role == .shared,source:origin,
                               png:matched,keywords:entry.title + " " + (local?.name ?? ""))
        }
        if key.hasPrefix("com.adobe.csxs.") {
            return RemnantName(title:"Adobe · 扩展服务",detail:"多个 Adobe 应用可能共用",
                               symbol:"puzzlepiece.extension.fill",brand:"adobe",recognized:true,
                               component:true,shared:true,source:"Adobe CSXS 组件标识",png:matched,keywords:app.name)
        }
        let parts = app.bundleID.split(separator:".").map(String.init)
        let common = ["helper","agent","service","update","updater","installer","launcher","app","settings","macos","preferences","default","shared","cache","data","client"]
        if let local {
            let component = common.contains(parts.last?.lowercased() ?? "") || key.hasPrefix("unity.defaultcompany.")
            return RemnantName(title:local.name,detail:"本机应用记录",symbol:"app.fill",brand:nil,
                               recognized:true,component:component,shared:false,source:origin,png:local.png,keywords:app.name)
        }
        var title = parts.last ?? app.name, detail = "归属未确认", symbol = "questionmark.square.fill"
        var shared = false
        if RemnantGroupKind.isTestIdentifier(app.bundleID) {
            let suffix = String(app.bundleID.suffix(4)).uppercased()
            if key.hasPrefix("local.aiwatch.") {
                title = "AIWatch · 悬浮预览 " + suffix
                detail = "本地测试偏好"
            } else if key.hasPrefix("local.lens.") {
                title = "Lens · 测试 " + suffix
                detail = "本地测试偏好"
            } else {
                title = key.hasSuffix(".shelfqa") ? "随手盒 · 测试版" : "随手盒 · 示例程序"
                detail = "本地测试偏好"
            }
            symbol = "hammer.fill"
        } else if key.hasPrefix("unity.defaultcompany.") {
            title = "Unity 项目 · " + (parts.last ?? "")
            detail = "默认项目标识，可能含游戏存档"
            symbol = "gamecontroller.fill"
        } else if key.hasPrefix("local.") && parts.count >= 3 {
            let tag = String(parts.last?.prefix(4) ?? "")
            let name = parts[1].prefix(1).uppercased() + parts[1].dropFirst()
            if parts.dropFirst().contains(where: { $0.lowercased() == "tests" }) {
                title = name + " · 本地测试 " + tag
            } else if let last = parts.last, last.count > 36, UUID(uuidString:String(last.suffix(36))) != nil {
                title = name + " · 临时组件 " + last.suffix(4)
            } else {
                title = (parts.last ?? name) + " · 本地工具"
            }
            detail = "根据本地标识推测"
            symbol = "hammer.fill"
        } else if parts.count >= 3 {
            let parents = (2..<parts.count).reversed().map { parts.prefix($0).joined(separator:".").lowercased() }
            if let owner = parents.first(where: { directory[$0] != nil || badges[$0] != nil }) {
                title = (directory[owner]?.title ?? badges[owner]?.name ?? "") + " · 可能的组件"
                detail = "只匹配到标识前缀，归属未确认"
                symbol = "puzzlepiece.extension.fill"
                shared = true
            } else {
                let suffix = parts.last?.lowercased() ?? ""
                if common.contains(suffix) {
                    title = parts[parts.count-2] + " · 未确认组件"
                    symbol = "puzzlepiece.extension.fill"
                }
            }
        }
        return RemnantName(title:title,detail:detail,symbol:symbol,brand:nil,recognized:false,
                            component:true,shared:shared,source:"仅根据标识推测，暂无可靠的软件记录",png:nil,keywords:app.name)
    }
}

