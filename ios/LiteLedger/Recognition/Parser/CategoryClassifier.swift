import Foundation

struct CategoryMatch: Sendable {
    let categoryId: String
    let categoryName: String
    let matchedByRule: Bool
}

/// 中文商户与关键词本地分类器（与 Android CategoryClassifier.kt 词典保持一致）
enum CategoryClassifier {
    private static let homemadeKeywords = [
        "盒马", "叮咚买菜", "朴朴", "小象超市", "美团买菜", "永辉", "菜市场", "农贸", "菜店",
        "生鲜", "蔬果", "蔬菜", "水果", "猪肉", "牛肉", "鸡肉", "海鲜", "水产", "鸡蛋",
        "面粉", "生粉", "酵母", "大米", "食用油", "酱油", "调料", "食材", "买菜", "山姆",
        "沃尔玛", "大润发", "华润万家", "物美", "钱大妈", "百果园", "鲜丰水果"
    ]

    private static let takeoutKeywords = [
        "瑞幸", "星巴克", "starbucks", "luckin", "喜茶", "奈雪", "霸王茶姬", "蜜雪冰城", "茶百道",
        "古茗", "沪上阿姨", "一点点", "库迪", "manner", "美团外卖", "饿了么", "肯德基", "kfc",
        "麦当劳", "mcdonald", "汉堡王", "必胜客", "海底捞", "西贝", "太二", "外婆家", "绿茶",
        "萨莉亚", "沙县", "兰州拉面", "麻辣烫", "烧烤", "火锅", "烤肉", "奶茶", "咖啡", "早餐",
        "午餐", "晚餐", "夜宵", "餐饮", "饭店", "酒楼", "餐厅", "小吃", "快餐", "食堂", "面包",
        "蛋糕", "甜品", "烘焙", "好利来", "鲍师傅", "全家", "罗森", "7-11", "711", "美宜佳", "便利店"
    ]

    private static let transportKeywords = [
        "滴滴", "高德打车", "曹操出行", "t3出行", "花小猪", "享道", "出租车", "网约车", "快车",
        "专车", "顺风车", "地铁", "公交", "通卡", "羊城通", "深圳通", "一卡通", "乘车码",
        "12306", "中国铁路", "高铁", "火车票", "机票", "航空", "航旅", "中石化", "中石油",
        "加油站", "加油", "充电桩", "特来电", "星星充电", "高速", "etc", "停车费", "停车场",
        "哈啰", "青桔", "美团单车", "摩拜", "共享单车"
    ]

    private static let shoppingKeywords = [
        "淘宝", "天猫", "京东", "拼多多", "唯品会", "得物", "抖音电商", "小红书", "闲鱼",
        "名创优品", "优衣库", "uniqlo", "zara", "无印良品", "muji", "屈臣氏", "丝芙兰",
        "apple store", "苹果", "小米之家", "华为商城", "迪卡侬", "宜家", "ikea", "超市",
        "百货", "商场", "万象城", "服饰", "鞋包", "化妆品", "护肤", "日用品", "快递", "顺丰", "菜鸟"
    ]

    private static let housingKeywords = [
        "房租", "租金", "自如", "贝壳", "链家", "物业费", "物业", "电费", "国家电网", "南方电网",
        "水费", "自来水", "燃气费", "天然气", "煤气", "暖气", "宽带", "话费", "中国移动",
        "中国联通", "中国电信", "充话费", "家政", "保洁", "维修"
    ]

    private static let entertainmentKeywords = [
        "电影", "影城", "万达影城", "猫眼", "淘票票", "网易云音乐", "qq音乐", "酷狗", "爱奇艺",
        "腾讯视频", "优酷", "芒果tv", "哔哩哔哩", "b站", "steam", "任天堂", "playstation",
        "游戏", "充值", "王者荣耀", "原神", "ktv", "密室", "剧本杀", "酒吧", "足浴", "按摩",
        "旅游", "景区", "门票", "酒店", "民宿", "携程", "去哪儿", "飞猪", "同程", "健身房"
    ]

    private static let medicalKeywords = [
        "医院", "人民医院", "中心医院", "诊所", "门诊", "挂号", "体检", "口腔", "牙科", "眼科",
        "药房", "大药房", "药店", "海王星辰", "益丰", "老百姓大药房", "国大药房", "美团买药",
        "京东健康", "阿里健康", "医保", "核酸", "疫苗"
    ]

    private static let educationKeywords = [
        "书店", "新华书店", "当当", "微信读书", "得到", "极客时间", "知乎", "课程", "培训",
        "学费", "考试", "报名费", "文具", "打印", "复印", "考研", "英语", "驾校"
    ]

    private static let investGoldKeywords = ["黄金", "积存金", "金条", "黄金etf", "实物黄金", "存金宝"]
    private static let investFundKeywords = ["基金", "定投", "蚂蚁财富", "天天基金", "理财通", "指数基金", "货币基金", "债基"]
    private static let salaryKeywords = ["工资", "薪资", "发薪", "薪酬", "月薪", "代发工资"]
    private static let bonusKeywords = ["奖金", "年终奖", "绩效", "分红", "补贴", "津贴", "报销"]
    private static let incomeInvestKeywords = ["利息", "收益", "结息", "分红到账", "理财收益", "赎回收益"]
    private static let parttimeKeywords = ["兼职", "副业", "稿费", "外包", "劳务", "闲鱼收款"]

    static func classify(
        type: TransactionType,
        merchant: String,
        contextText: String,
        customCategories: [CustomCategoryDef] = []
    ) -> CategoryMatch {
        switch type {
        case .lend, .borrow, .lendRepay, .borrowRepay:
            return CategoryMatch(categoryId: "loan", categoryName: "借还", matchedByRule: true)
        default:
            break
        }

        let available = CategoryCatalog.forType(type, custom: customCategories)
        let combined = "\(merchant) \(contextText)".lowercased()

        // 1. 优先匹配用户自定义分类
        if let customMatch = available.first(where: { $0.isCustom && $0.name.count >= 2 && combined.contains($0.name.lowercased()) }) {
            return CategoryMatch(categoryId: customMatch.id, categoryName: customMatch.name, matchedByRule: true)
        }

        // 2. 内置规则词典
        let id: String
        if type == .income {
            if investGoldKeywords.contains(where: { combined.contains($0) }) { id = "income_gold" }
            else if investFundKeywords.contains(where: { combined.contains($0) }) { id = "income_fund" }
            else if salaryKeywords.contains(where: { combined.contains($0) }) { id = "salary" }
            else if bonusKeywords.contains(where: { combined.contains($0) }) { id = "bonus" }
            else if incomeInvestKeywords.contains(where: { combined.contains($0) }) { id = "investment" }
            else if parttimeKeywords.contains(where: { combined.contains($0) }) { id = "parttime" }
            else { id = "salary" }
        } else {
            if investGoldKeywords.contains(where: { combined.contains($0) }) { id = "invest_gold" }
            else if investFundKeywords.contains(where: { combined.contains($0) }) { id = "invest_fund" }
            else if homemadeKeywords.contains(where: { combined.contains($0) }) { id = "food_homemade" }
            else if takeoutKeywords.contains(where: { combined.contains($0) }) { id = "food_takeout" }
            else if transportKeywords.contains(where: { combined.contains($0) }) { id = "transport" }
            else if medicalKeywords.contains(where: { combined.contains($0) }) { id = "medical" }
            else if housingKeywords.contains(where: { combined.contains($0) }) { id = "housing" }
            else if educationKeywords.contains(where: { combined.contains($0) }) { id = "education" }
            else if entertainmentKeywords.contains(where: { combined.contains($0) }) { id = "entertainment" }
            else if shoppingKeywords.contains(where: { combined.contains($0) }) { id = "shopping" }
            else { id = "other" }
        }

        let resolved = available.first(where: { $0.id == id }) ?? CategoryCatalog.byId(id, custom: customCategories)
        let matched = id != "other" && !(type == .income && id == "salary" && !salaryKeywords.contains(where: { combined.contains($0) }))
        return CategoryMatch(categoryId: resolved.id, categoryName: resolved.name, matchedByRule: matched)
    }

    static func resolveExistingCategory(
        type: TransactionType,
        aiCategory: String?,
        aiSubCategory: String?,
        merchant: String,
        remark: String,
        customCategories: [CustomCategoryDef] = []
    ) -> CategoryMatch {
        switch type {
        case .lend, .borrow, .lendRepay, .borrowRepay:
            return CategoryMatch(categoryId: "loan", categoryName: "借还", matchedByRule: true)
        default:
            break
        }

        let available = CategoryCatalog.forType(type, custom: customCategories)
        let raw = aiCategory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !raw.isEmpty {
            if let exactId = available.first(where: { $0.id.caseInsensitiveCompare(raw) == .orderedSame }) {
                return CategoryMatch(categoryId: exactId.id, categoryName: exactId.name, matchedByRule: true)
            }
            if let exactName = available.first(where: { $0.name.caseInsensitiveCompare(raw) == .orderedSame }) {
                return CategoryMatch(categoryId: exactName.id, categoryName: exactName.name, matchedByRule: true)
            }
            if let partial = available.first(where: { $0.name.localizedCaseInsensitiveContains(raw) || raw.localizedCaseInsensitiveContains($0.name) }) {
                return CategoryMatch(categoryId: partial.id, categoryName: partial.name, matchedByRule: true)
            }
            if raw.contains("餐饮") || raw.contains("美食") || raw.contains("饮食") {
                let hint = "\(aiSubCategory ?? "") \(merchant) \(remark)".lowercased()
                let targetId = homemadeKeywords.contains(where: { hint.contains($0) }) ? "food_homemade" : "food_takeout"
                let cat = CategoryCatalog.byId(targetId, custom: customCategories)
                return CategoryMatch(categoryId: cat.id, categoryName: cat.name, matchedByRule: true)
            }
        }

        let context = [aiCategory, aiSubCategory, remark].compactMap { $0 }.joined(separator: " ")
        return classify(type: type, merchant: merchant, contextText: context, customCategories: customCategories)
    }
}
