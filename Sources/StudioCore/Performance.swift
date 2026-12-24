import Foundation

/// Only links and performance notes are included. The audition is made locally.
public struct Performance: Sendable {
    public let line: String
    public let rate: Int
    /// Approximate pitch centre of a role audition. A fixed narration source
    /// can otherwise bias the whole collection high or low. Not used live.
    public let previewHz: Float?
    public let cue: String
    public let keywords: String
    public let reference: URL?

    init(_ line: String, _ rate: Int, _ previewHz: Float?, _ cue: String, _ keywords: String, _ link: String? = nil) {
        self.line = line
        self.rate = rate
        self.previewHz = previewHz
        self.cue = cue
        self.keywords = keywords
        reference = link.flatMap(URL.init(string:))
    }

    public static let comparison = Performance("咦？最后一块小饼干，怎么跑到你口袋里啦？", 182, nil,
                                              "选「同句对比」听不同音色处理同一句话的区别。", "")
    static func demo(_ slug: String) -> String {
        "https://link-ai.tech/voices/zh_" + slug + "_uranus_bigtts"
    }

    private static let forest = "https://tv.cctv.com/2012/01/20/VIDE1354803762433790.shtml"
    private static let guide = "https://github.com/lanlan-blue/voxloom/blob/main/docs/VoiceReferences.md"
    static let catalog: [String: Performance] = [
        "xionger": Performance("熊大！俺饿啦！你瞅瞅，俺的蜂蜜咋没了呀？", 188, 240,
            "「熊大」喊长点儿，「俺」带点鼻音。放轻最后的「呀」，让尾音往上走。", "熊出没 二熊 熊2 憨憨 狗熊 东北", forest),
        "nailong": Performance("等等！这颗小星星，怎么吃起来像蛋黄呀？", 191, 375,
            "圆起嘴说短句，停半拍再突然拔高。太尖时把共振峰往左移。", "小七 黄龙 恐龙 奶隆", "https://www.bilibili.com/bangumi/play/ep453031"),
        "naiwa": Performance("嘘，小兔子睡着啦。我们轻轻地走，好不好？", 149, 330,
            "轻声起句，放慢咬字。把最后两个字说得又轻又短。", "奶气萌娃 呆萌奶娃 萌宝 宝宝 婴儿 小孩 童音 奶音", nil),
        "naiwa-frog": Performance("呱？我刚学会游泳，荷叶就飘走啦！", 201, 277,
            "把元音说扁一点，断开每个笑音，尾字由低往高滑。", "蛙蛙 青蛙 奶呱", nil),
        "xiongda": Performance("熊二！你搁这儿瞅啥呢？光头强又来砍树了！", 198, 160,
            "「熊二」两个字咬实，「搁这儿」连读。后半句加快，最后一个字下压。", "熊出没 大熊 狗熊 东北", forest),
        "guangtouqiang": Performance("哎呀，刚修好的小货车，轮子又去哪儿了？", 212, 185,
            "先叹气，后半句连起来说，重音落在问句末尾。", "熊出没 强哥 伐木工", "https://tv.cctv.com/2014/02/09/VIDE1438141926751774.shtml"),
        "lanyangyang": Performance("再睡五分钟，蛋糕来了记得叫醒我哦。", 146, 250,
            "带着哈欠说话，拖长元音，收尾时松开嘴唇。", "喜羊羊 懒洋洋 小羊", "https://tv.cctv.com/2026/02/28/VIDENsywIa4tv1bA6xYmcfKx260228.shtml"),
        "huitailang": Performance("嘿嘿，这回可跑不掉了！等、等等，咋是我掉下去了？", 201, 202,
            "起句带笑，略提音。两个「等」之间停一下，后半句突然着急起来。", "喜羊羊 灰太郎 狼王", "https://www.bilibili.com/bangumi/play/ep824706"),
        "labixiaoxin": Performance("妈妈，我只是帮冰箱，消灭了两块布丁哦。", 157, 173,
            "略带鼻音，故意停错一拍，尾音慢慢向下滑。", "小新 蜡笔 搞怪", "https://hamivideo.hinet.net/product/30028.do"),
        "paidaxing": Performance("我想起来了，我刚刚，忘了自己要想什么。", 139, 121,
            "放松下巴，分三段说，留出思考的空白。", "海星 比奇堡", "https://tv.cctv.com/2012/11/11/VIDE1365308208042916.shtml"),
        "haimianbaobao": Performance("哈哈！今天的第一份早餐，送给最早起床的水母！", 214, 277,
            "笑着起声，重音向上跳。试着把笑声由低到高，末尾轻轻转假声。", "海绵 比奇堡", "https://tv.cctv.com/2013/08/07/VIDE1375855390949454.shtml"),
        "sunwukong": Performance("嘿，借朵云赶路，日落之前就到花果山！", 202, 293,
            "起声要脆，句子中间换气，收尾干净有力。", "齐天大圣 西游记 猴哥 猴子 悟空", "https://tv.cctv.com/2013/10/26/VIDE95HOjs8F3cW0k3lGsseA131026.shtml"),
        "taoqishaonv": Performance("快看，云朵变成了一只粉色的小猫！", 191, 246,
            "带着笑意开口，最后一个词轻轻抬高。", "少女 女声 甜妹 萝莉 甜美", demo("female_tianmeitaozi")),
        "yuanqizhengtai": Performance("三，二，一！谁先跑到那盏路灯谁就赢。", 204, 239,
            "短促有力地起音，倒数的时候逐渐加快。", "男孩 正太 小朋友 童声", demo("male_liangsangmengzai")),
        "wenrouxuejie": Performance("天快黑了，我陪你走到下一个路口吧。", 163, 224,
            "放轻字头，连读元音，让尾字自然淡下去。", "女声 温暖 治愈 耳语", demo("female_wenrouxiaoya")),
        "qinglengyujie": Performance("时间刚好，下一班车，去海边。", 174, 192,
            "减少起伏，缩短每句最后一个字。", "女声 高冷 成熟", demo("female_gaolengyujie")),
        "yangguangxuezhang": Performance("走啊，操场还有位置，我给你留了一瓶汽水。", 196, 152,
            "像在招呼朋友，语气自然，重音靠前。", "男声 青年 少年 校园", demo("male_kailangxuezhang")),
        "aojiaobazong": Performance("车在楼下，伞在门口，咖啡给你加了糖。", 160, 107,
            "平稳地分三段说，每次停顿都短一点。", "男声 总裁 冷酷 霸道", demo("male_aojiaobazong")),
        "cixingdashu": Performance("深夜的灯还亮着，欢迎回来，老朋友。", 155, 114,
            "气流平稳，像在安静房间里给一位朋友说话。", "男声 电台 低沉 叔音 配音", demo("male_cixingjieshuonan")),
        "dichenqipao": Performance("嘘，听见了吗？窗外的雨，终于停了。", 144, 108,
            "小声慢读，少用力，留出句尾的气声。", "男声 气泡音 烟嗓 低音炮", demo("male_shenyeboke")),
        "gushiyeye": Performance("从前啊，山脚下住着一位会修月亮的木匠。", 141, 130,
            "每个逗号停一拍，留住长音上的细小起伏。", "老年 老爷爷 老人 说书", guide),
        "laokenainai": Performance("哎，外头风大，先来喝碗热乎乎的汤。", 175, 225,
            "第一声拉长一些，后半句带笑意念快一点。", "老年 婆婆 老人 女声", demo("female_popo")),
        "jingqiangzhanggui": Performance("您里边儿请！今儿这壶茶，我给您满上。", 189, 171,
            "试试儿化音，重读招呼语，后面接得快一些。", "北京话 相声 老板 店小二", guide),
        "wulinxiake": Performance("山高水长，咱们明年春天，桥头再见。", 164, 154,
            "字音饱满，稍停半拍再说最后四个字。", "侠客 武侠 江湖 古风 男声", demo("male_qingcang")),
        "clean": Performance("听一听，这是我还没加任何效果的声音。", 182, nil, "关闭效果可以随时比较原声。", "正常 干声 yuansheng"),
        "orbit": Performance("飞船已经进入轨道，窗外就是地球。", 170, nil, "像在读一份航行日志。", "太空 宇航员"),
        "bass": Performance("夜深了，和我一起听听城市的心跳。", 158, nil, "放慢语速，让下巴放松。", "男低音"),
        "chip": Performance("等我一下，我的小翅膀就快长出来了！", 210, nil, "快速连读，尾字向上跳。", "小鸡 花栗鼠"),
        "byte": Performance("系统就绪，正在连接下一个信号源。", 176, nil, "每个字保持相同的力度。", "机器人 电子 robot"),
        "trick": Performance("别回头，猜猜我把你的影子藏在哪里。", 195, nil, "先悄声说话，再放大笑声。", "恶作剧"),
        "wisp": Performance("有人吗？走廊尽头的门，怎么又开了。", 143, nil, "让每句之间的回声散开。", "鬼魂 恐怖"),
        "am": Performance("各位听众，今天的气温是二十三度。", 187, nil, "字头清楚，注意停连。", "广播 收音机 对讲机"),
        "ufo": Performance("地球朋友，请问最近的充电站在哪儿？", 196, nil, "让问题听起来有点好奇。", "飞碟"),
        "luna": Performance("摘一颗星星，放进你的梦里。", 161, nil, "轻柔地拉长最后一个字。", "仙女 空灵"),
        "wolf": Performance("是谁，在午夜敲响了城堡的大门？", 148, nil, "压低声量，逐字强调。", "魔王 反派"),
        "host": Performance("欢迎来到织声电台，今天的好心情，开始派送！", 202, nil, "带笑开口，轻快连读。", "直播 播音")
    ]
}

public extension Voice {
    var performance: Performance { Performance.catalog[id] ?? .comparison }

    func matches(_ query: String) -> Bool {
        let term = query.lowercased().filter { !$0.isWhitespace }
        if term.isEmpty { return true }
        let index = [name, subtitle, performance.keywords, id].joined(separator: " ").lowercased()
        if index.contains(term) { return true }
        let latin = name.applyingTransform(.toLatin, reverse: false)?
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "zh_CN"))
            .lowercased().filter { !$0.isWhitespace }
        return latin?.contains(term) ?? false
    }
}
