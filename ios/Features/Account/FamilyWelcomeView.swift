import SwiftUI

/// 家用版第一次打开时的说明和同意。同意后才进入 App。
struct FamilyWelcomeView: View {
    let onAgree: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("这是给家里人试用的测试版，不在 App Store 上架，没有账户，也不收费。")
                        .font(.body)
                    item("iphone", "数据只在这台手机上",
                         "画像、饮食记录和照片都存在手机里，没有服务器，也不会同步到别的设备。换手机或删掉 App 前，请在“我”里导出备份。")
                    item("sparkles", "AI 由手机直接调用模型服务",
                         "打开 AI 后，推荐、拍照识别、做菜问答和每周回顾会把需要的内容（画像摘要、今天的摄入、候选菜谱、照片）直接发给阿里云的大模型服务（阿里云 Model Studio 的通义千问，服务器在新加坡），不经过别的服务器。位置和店名不发。可以在“我 › AI 设置”里关掉 AI，关掉后全部用本机规则。")
                    item("checkmark.shield", "忌口由代码把关",
                         "过敏和忌口由 App 的规则先筛，模型的回答再检查一遍；不合格的会被丢掉。外出就餐时仍请向店员确认过敏原。")
                    item("cross.case", "不是医疗建议",
                         "热量和营养素是估算。有疾病、怀孕或特殊饮食需要时，请听医生或注册营养师的。")
                }
                .padding()
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    onAgree()
                } label: {
                    Text("我知道了，开始使用").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding()
                .accessibilityIdentifier("family.agree")
            }
            .navigationTitle("Nuo 家用测试版")
        }
    }

    private func item(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title3).frame(width: 28).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
