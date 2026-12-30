# NoteGoose

Android 移植项目的更新记录统一写入根目录的 [CHANGELOG.md](CHANGELOG.md)，按日期倒序排列。README 保留使用说明和更新记录链接。

原版 Swift 工程、`Packages/` 与工具保留在仓库根目录，安卓端独立工程位于 `android/`。使用与构建方式见 [安卓指南](android/README.md)。两个平台共享文件规范、示例和原生手写代码。

## 安卓工程

- 从 `android/` 运行 Gradle。设计库由 `includeBuild` 引入，路径由 `colorosKit` 指定。应用内交互控件使用 `CoTheme`、UIKit 组件与颜色、字号及动效令牌。画布负责绘制纸面和笔记内容。
- `app/src/main/cpp` 经 JNI 复用 `Packages/InkModel` 和 `Tools/GoogleInkWindow`。变更依赖版本时需要核对两个平台的提交号和归档摘要。绘制用单精度，保存页面坐标和裁剪、旋转时保留双精度。
- `Desk` 管理界面与串行资料库访问，`Editor` 发布不可变页面快照。`InkView` 处理输入及按页缓存，提交手势前核实页面和位置。音频回放跟随时间标记时应避开正在编辑的对象和活动手势。
- 资料库格式见 [BACKUP.md](docs/format/BACKUP.md)。SQLite 表定义和触发器参与原版校验。正文、资源索引和操作历史在同一事务内修改，跨笔记移动还需同步两本笔记的记录。检查撤销和恢复时参考 `Packages/Persistence/PageCommands.swift`。删除原件前检查其他笔记、版本、历史、剪贴板和收藏的引用。
- `Exchange` 处理 `.ngexport`、`.ngbackup` 和目录导入。导入时校验归档摘要、资源属性和引用，恢复整库使用新目录。用 `NotebookIntegrityTest` 的相关方法和 `Tools/notegoose_extract.py` 复核格式。
- `PenFeedback` 通过同签名的显式服务绑定 Stylo2 Haptics。两端 `IPenFeedback.aidl` 必须一致。预设笔型、落笔、抬笔、退出编辑与状态查询各自有明确的生命周期。笔身震感只在真实手写笔接触画布时启动。

## 提交范围

不提交外部设计库、本地 SDK 路径、签名材料、设备文件、临时资料库和构建产物。安卓的显示名与图标在自己的资源目录维护。原版构建与测试入口见 [BUILD.md](BUILD.md) 和 [TESTING.md](TESTING.md)。
