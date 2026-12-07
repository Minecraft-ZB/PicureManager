/**
 * Reusable Chinese Homophone + Fuzzy-Pinyin + Mixed-Script Automotive Search Engine.
 * Zero external dependencies — works identically in Node.js, Browser, and Mobile WebView.
 */

// 404 strictly monotonic Mandarin Pinyin boundary anchors under Intl.Collator('zh-CN-u-co-pinyin')
const PINYIN_ANCHORS = [
  ['a','啊'],['ai','哎'],['an','安'],['ang','肮'],['ao','凹'],
  ['ba','八'],['bai','掰'],['ban','班'],['bang','邦'],['bao','包'],['bei','杯'],['ben','奔'],['beng','崩'],['bi','逼'],['bian','边'],['biao','标'],['bie','憋'],['bin','宾'],['bing','冰'],['bo','波'],['bu','逋'],
  ['ca','擦'],['cai','猜'],['can','餐'],['cang','仓'],['cao','操'],['ce','册'],['cen','岑'],['ceng','蹭'],['cha','叉'],['chai','拆'],['chan','掺'],['chang','昌'],['chao','抄'],['che','车'],['chen','琛'],['cheng','称'],['chi','吃'],['chong','充'],['chou','抽'],['chu','出'],['chua','歘'],['chuai','揣'],['chuan','川'],['chuang','窗'],['chui','吹'],['chun','春'],['chuo','戳'],['ci','疵'],['cong','匆'],['cou','凑'],['cu','粗'],['cuan','蹿'],['cui','催'],['cun','村'],['cuo','搓'],
  ['da','搭'],['dai','呆'],['dan','丹'],['dang','当'],['dao','刀'],['de','德'],['den','扽'],['deng','登'],['di','低'],['dia','嗲'],['dian','掂'],['diao','刁'],['die','爹'],['ding','丁'],['diu','丢'],['dong','东'],['dou','兜'],['du','督'],['duan','端'],['dui','堆'],['dun','吨'],['duo','多'],
  ['e','鹅'],['ei','诶'],['en','恩'],['eng','鞥'],['er','儿'],
  ['fa','发'],['fan','帆'],['fang','方'],['fei','飞'],['fen','分'],['feng','风'],['fiao','覅'],['fo','仏'],['fou','缶'],['fu','夫'],
  ['ga','嘎'],['gai','该'],['gan','干'],['gang','刚'],['gao','高'],['ge','哥'],['gei','给'],['gen','根'],['geng','更'],['gong','工'],['gou','勾'],['gu','姑'],['gua','瓜'],['guai','乖'],['guan','关'],['guang','光'],['gui','归'],['gun','滚'],['guo','锅'],
  ['ha','哈'],['hai','嗨'],['han','酣'],['hang','夯'],['hao','蒿'],['he','喝'],['hei','黑'],['hen','痕'],['heng','哼'],['hong','轰'],['hou','齁'],['hu','呼'],['hua','花'],['huai','怀'],['huan','欢'],['huang','荒'],['hui','灰'],['hun','昏'],['huo','豁'],
  ['ji','机'],['jia','家'],['jian','尖'],['jiang','江'],['jiao','交'],['jie','阶'],['jin','斤'],['jing','京'],['jiong','窘'],['jiu','究'],['ju','居'],['juan','捐'],['jue','撅'],['jun','军'],
  ['ka','咖'],['kai','开'],['kan','刊'],['kang','康'],['kao','尻'],['ke','科'],['kei','剋'],['ken','肯'],['keng','坑'],['kong','空'],['kou','抠'],['ku','枯'],['kua','夸'],['kuai','快'],['kuan','宽'],['kuang','筐'],['kui','亏'],['kun','昆'],['kuo','扩'],
  ['la','拉'],['lai','来'],['lan','兰'],['lang','狼'],['lao','捞'],['le','勒'],['lei','雷'],['leng','棱'],['li','哩'],['lia','俩'],['lian','连'],['liang','良'],['liao','撩'],['lie','列'],['lin','林'],['ling','凌'],['liu','溜'],['long','龙'],['lou','搂'],['lu','噜'],['lv','驴'],['luan','孪'],['lue','略'],['lun','抡'],['luo','罗'],
  ['ma','妈'],['mai','埋'],['man','蛮'],['mang','忙'],['mao','猫'],['me','么'],['mei','枚'],['men','闷'],['meng','蒙'],['mi','咪'],['mian','眠'],['miao','喵'],['mie','咩'],['min','民'],['ming','名'],['miu','谬'],['mo','摸'],['mou','谋'],['mu','母'],
  ['na','那'],['nai','乃'],['nan','南'],['nang','囊'],['nao','挠'],['ne','呢'],['nei','内'],['nen','嫩'],['neng','能'],['ni','妮'],['nian','拈'],['niang','娘'],['niao','鸟'],['nie','捏'],['nin','您'],['ning','宁'],['niu','妞'],['nong','农'],['nou','耨'],['nu','奴'],['nv','女'],['nuan','暖'],['nue','虐'],['nuo','挪'],
  ['o','哦'],['ou','欧'],
  ['pa','趴'],['pai','拍'],['pan','潘'],['pang','乓'],['pao','抛'],['pei','胚'],['pen','喷'],['peng','烹'],['pi','批'],['pian','偏'],['piao','飘'],['pie','撇'],['pin','拼'],['ping','乒'],['po','坡'],['pou','剖'],['pu','扑'],
  ['qi','七'],['qia','掐'],['qian','千'],['qiang','枪'],['qiao','敲'],['qie','切'],['qin','亲'],['qing','青'],['qiong','穹'],['qiu','秋'],['qu','区'],['quan','圈'],['que','缺'],['qun','群'],
  ['ran','然'],['rang','嚷'],['rao','饶'],['re','惹'],['ren','人'],['reng','扔'],['ri','日'],['rong','容'],['rou','柔'],['ru','如'],['rua','挼'],['ruan','软'],['rui','蕊'],['run','润'],['ruo','若'],
  ['sa','撒'],['sai','腮'],['san','三'],['sang','桑'],['sao','骚'],['se','色'],['sen','森'],['seng','僧'],['sha','沙'],['shai','筛'],['shan','山'],['shang','商'],['shao','烧'],['she','奢'],['shei','谁'],['shen','申'],['sheng','升'],['shi','诗'],['shou','收'],['shu','书'],['shua','刷'],['shuai','衰'],['shuan','栓'],['shuang','双'],['shui','水'],['shun','吮'],['shuo','说'],['si','丝'],['song','松'],['sou','搜'],['su','苏'],['suan','酸'],['sui','虽'],['sun','孙'],['suo','缩'],
  ['ta','他'],['tai','胎'],['tan','坍'],['tang','汤'],['tao','涛'],['te','特'],['teng','疼'],['ti','梯'],['tian','天'],['tiao','挑'],['tie','贴'],['ting','厅'],['tong','通'],['tou','偷'],['tu','凸'],['tuan','湍'],['tui','推'],['tun','吞'],['tuo','托'],
  ['wa','挖'],['wai','歪'],['wan','弯'],['wang','汪'],['wei','威'],['wen','温'],['weng','翁'],['wo','窝'],['wu','乌'],
  ['xi','西'],['xia','瞎'],['xian','先'],['xiang','香'],['xiao','肖'],['xie','些'],['xin','心'],['xing','星'],['xiong','兄'],['xiu','休'],['xu','虚'],['xuan','宣'],['xue','靴'],['xun','勋'],
  ['ya','丫'],['yan','烟'],['yang','央'],['yao','腰'],['ye','耶'],['yi','一'],['yin','音'],['ying','英'],['yo','哟'],['yong','拥'],['you','优'],['yu','淤'],['yuan','冤'],['yue','约'],['yun','晕'],
  ['za','匝'],['zai','灾'],['zan','簪'],['zang','脏'],['zao','遭'],['ze','则'],['zei','贼'],['zen','怎'],['zeng','增'],['zha','扎'],['zhai','斋'],['zhan','占'],['zhang','张'],['zhao','招'],['zhe','遮'],['zhei','这'],['zhen','真'],['zheng','争'],['zhi','之'],['zhong','中'],['zhou','周'],['zhu','朱'],['zhua','抓'],['zhuai','拽'],['zhuan','专'],['zhuang','装'],['zhui','追'],['zhun','准'],['zhuo','卓'],['zi','资'],['zong','宗'],['zou','邹'],['zu','租'],['zuan','钻'],['zui','嘴'],['zun','尊'],['zuo','作']
];

// Common polyphonic characters in Chinese automotive modification domain
const CHAR_PY_OVERRIDES = {
  '塞': 'sai', '车': 'che', '长': 'chang', '重': 'chong', '行': 'xing',
  '调': 'tiao', '藏': 'zang', '乐': 'le', '卡': 'ka', '壳': 'ke',
  '降': 'jiang', '露': 'lu', '绿': 'lv', '率': 'lv', '系': 'xi',
  '刹': 'sha', '扁': 'bian', '薄': 'bao', '贴': 'tie', '粘': 'zhan',
  '弹': 'tan', '着': 'zhe', '数': 'shu', '模': 'mo', '都': 'dou',
  '参': 'can', '差': 'cha', '传': 'chuan', '倒': 'dao', '得': 'de',
  '干': 'gan', '划': 'hua', '混': 'hun', '间': 'jian', '角': 'jiao',
  '劲': 'jin', '量': 'liang', '落': 'luo', '抹': 'mo', '宁': 'ning',
  '喷': 'pen', '片': 'pian', '铺': 'pu', '切': 'qie', '圈': 'quan',
  '色': 'se', '省': 'sheng', '盛': 'sheng', '似': 'si', '提': 'ti',
  '为': 'wei', '相': 'xiang', '削': 'xue', '压': 'ya', '应': 'ying',
  '载': 'zai', '折': 'zhe', '正': 'zheng', '中': 'zhong', '转': 'zhuan',
};

// Domain concept lexicon: canonical label -> synonyms / spoken aliases / English / abbreviations / common typos
export const DOMAIN_CONCEPTS = [
  // Brands & Models — Rolls-Royce
  { id: 'rolls_royce', canonical: '劳斯莱斯', aliases: ['劳斯莱斯', '大劳', '劳斯', 'rr', 'rolls', 'rollsroyce'] },
  { id: 'cullinan', canonical: '库里南', aliases: ['库里南', '裤里难', '苦力难', '古里南', '酷里南', 'cullinan', 'kln'] },
  { id: 'wraith', canonical: '魅影', aliases: ['魅影', '媚影', '美影', '妹影', 'wraith'] },
  { id: 'ghost', canonical: '古思特', aliases: ['古思特', '古斯特', '古斯', 'ghost'] },
  { id: 'phantom', canonical: '幻影', aliases: ['幻影', '换影', 'phantom'] },
  { id: 'rr_spectre', canonical: '闪灵', aliases: ['劳斯莱斯闪灵', '闪灵', 'spectre'] },
  { id: 'rr_dawn', canonical: '曜影', aliases: ['劳斯莱斯曜影', '曜影', '耀影', 'dawn'] },

  // Brands & Models — Lamborghini
  { id: 'lamborghini', canonical: '兰博基尼', aliases: ['兰博基尼', '兰博', '蛮牛', 'lamborghini', 'lambo'] },
  { id: 'urus', canonical: 'Urus', aliases: ['urus', '乌鲁斯', '乌路斯', '优路斯', '尤鲁斯', '兰博suv'] },
  { id: 'lambo_huracan', canonical: '小牛/Huracan', aliases: ['小牛', 'huracan', '飓风'] },
  { id: 'lambo_aventador', canonical: '大牛/Aventador', aliases: ['大牛', 'aventador', 'revuelto'] },

  // Brands & Models — Porsche
  { id: 'porsche', canonical: '保时捷', aliases: ['保时捷', '波子', '保时节', 'porsche'] },
  { id: 'porsche_911', canonical: '保时捷911', aliases: ['保时捷911', '911turbo', '911', 'gt3', 'turbo'] },
  { id: 'panamera', canonical: '帕拉梅拉', aliases: ['帕拉梅拉', '帕拉美拉', '怕拉梅拉', '帕梅', '帕美', '大帕', 'panamera', 'plml', '0913'] },
  { id: 'cayenne', canonical: '卡宴', aliases: ['卡宴', '卡燕', 'cayenne'] },
  { id: 'macan', canonical: 'Macan', aliases: ['保时捷macan', 'macan', '迈凯'] },
  { id: 'taycan', canonical: 'Taycan', aliases: ['保时捷taycan', 'taycan'] },

  // Brands & Models — Mercedes-Benz (amg split out to independent kit concept; chassis codes promoted below)
  { id: 'mercedes', canonical: '奔驰', aliases: ['奔驰', '大奔', 'benz', 'mercedes'] },
  { id: 'g_class', canonical: '奔驰G级/大G', aliases: ['25款g63', '大g包围', '大g63', '大g500', '大g350', '大鸡63', '大g', '大鸡', '大机', '奔驰g', 'g级', 'g63', 'g580', 'g500', 'g350', 'gclass'] },
  { id: 's_class', canonical: '奔驰S级', aliases: ['奔驰s级', '奔驰s', 's级', 's480', 's580', 's450', 's500'] },
  { id: 'e_class', canonical: '奔驰E级', aliases: ['奔驰e级', '奔驰e', 'e级', 'e63', 'e300'] },
  { id: 'c_class', canonical: '奔驰C级', aliases: ['奔驰c级', '奔驰c', 'c级', 'c63', 'c260'] },
  { id: 'glc', canonical: '奔驰GLC', aliases: ['奔驰glc', 'glc63', 'glc'] },
  { id: 'gle', canonical: '奔驰GLE', aliases: ['奔驰gle', 'gle63', 'gle'] },
  { id: 'gls', canonical: '奔驰GLS', aliases: ['奔驰gls', 'gls600', 'gls450', 'gls', 'x167'] },
  { id: 'cla', canonical: '奔驰CLA', aliases: ['奔驰cla', 'cla45', 'cla'] },
  { id: 'v_class', canonical: '奔驰V级/威霆', aliases: ['v级', 'v260', '威霆', '商务车', 'eqv'] },
  { id: 'sprinter', canonical: '斯宾特', aliases: ['斯宾特', '思宾特', '斯宾德', 'sprinter'] },
  { id: 'maybach', canonical: '迈巴赫', aliases: ['迈巴赫', '麦巴赫', '买巴赫', 'maybach', 's680', 'gls600'] },

  // Brands & Models — BMW
  { id: 'bmw', canonical: '宝马', aliases: ['宝马', 'bmw'] },
  { id: 'bmw_7', canonical: '宝马7系', aliases: ['宝马7系', '宝马7', '7系', '七系', '老7', '新7', '760li'] },
  { id: 'bmw_3', canonical: '宝马3系', aliases: ['宝马3系', '宝马3', '3系', '三系', 'f30', 'g20'] },
  { id: 'bmw_5', canonical: '宝马5系', aliases: ['宝马5系', '宝马5', '5系', '五系', 'g30'] },
  { id: 'bmw_x5', canonical: '宝马X5', aliases: ['宝马x5', 'x5', 'g05'] },
  { id: 'bmw_x6', canonical: '宝马X6', aliases: ['宝马x6', 'x6', 'g06'] },
  { id: 'bmw_x7', canonical: '宝马X7', aliases: ['宝马x7', 'x7', 'g07'] },
  { id: 'bmw_m', canonical: '宝马M系', aliases: ['宝马m3', '宝马m4', '宝马m5', 'm3', 'm4', 'm5', 'g80', 'g82', 'f82'] },

  // Brands & Models — Land Rover
  { id: 'land_rover', canonical: '路虎', aliases: ['路虎', '陆虎', 'landrover'] },
  { id: 'range_rover_sport', canonical: '揽胜运动版', aliases: ['揽胜运动版', '揽胜运动', '运动版揽胜', '揽运'] },
  { id: 'range_rover', canonical: '揽胜', aliases: ['23款揽胜', '揽胜行政', '路虎行政', '大揽', '揽胜', '兰胜', '懒胜', '览胜', 'rangerover'] },
  { id: 'defender', canonical: '卫士', aliases: ['路虎卫士', '卫士110', '卫士90', '卫士', '威士', '未士', 'defender'] },

  // Brands & Models — Toyota / Lexus / Nissan
  { id: 'toyota', canonical: '丰田', aliases: ['丰田', 'toyota'] },
  { id: 'sienna', canonical: '赛那', aliases: ['赛那', '塞纳', '赛纳', '塞那', 'sienna'] },
  { id: 'granvia', canonical: '格瑞维亚', aliases: ['格瑞维亚', 'granvia'] },
  { id: 'lm', canonical: 'LM/雷尔法', aliases: ['lm套件', 'lm300', 'lm350', '雷尔法', '累尔法', 'lm'] },
  { id: 'alphard', canonical: '埃尔法/威尔法', aliases: ['埃尔法', '爱尔法', '艾尔法', '阿尔法', '威尔法', 'alphard', 'vellfire'] },
  { id: 'land_cruiser', canonical: '兰德酷路泽/陆巡', aliases: ['兰德酷路泽', '酷路泽', '陆巡', '陆地巡洋舰', 'landcruiser'] },
  { id: 'prado', canonical: '普拉多/霸道', aliases: ['普拉多', '霸道', 'prado'] },
  { id: 'patrol', canonical: '途乐', aliases: ['日产途乐', '途乐', 'patrol'] },
  { id: 'lexus', canonical: '雷克萨斯', aliases: ['雷克萨斯', '凌志', '雷车', 'lexus'] },
  { id: 'lexus_is', canonical: '雷克萨斯IS', aliases: ['雷克萨斯is', 'is250', 'is300', 'is350'] },
  { id: 'lexus_lx', canonical: '雷克萨斯LX', aliases: ['雷克萨斯lx', 'lx570', 'lx600'] },

  // First-Class Chassis Codes (independent concepts; propagate automatically to parent model & brand!)
  { id: 'chassis_w463', canonical: 'W463', aliases: ['w463', '463'] },
  { id: 'chassis_w464', canonical: 'W464', aliases: ['w464', 'w463a', '463a', '464'] },
  { id: 'chassis_w465', canonical: 'W465', aliases: ['w465', '465'] },
  { id: 'chassis_w222', canonical: 'W222', aliases: ['w222', '222'] },
  { id: 'chassis_w223', canonical: 'W223', aliases: ['w223', '223'] },
  { id: 'chassis_w213', canonical: 'W213', aliases: ['w213'] },
  { id: 'chassis_w214', canonical: 'W214', aliases: ['w214'] },
  { id: 'chassis_w205', canonical: 'W205', aliases: ['w205'] },
  { id: 'chassis_w206', canonical: 'W206', aliases: ['w206'] },
  { id: 'chassis_w447', canonical: 'W447', aliases: ['w447'] },
  { id: 'chassis_l405', canonical: 'L405', aliases: ['l405'] },
  { id: 'chassis_l460', canonical: 'L460', aliases: ['l460'] },
  { id: 'chassis_l494', canonical: 'L494', aliases: ['l494'] },
  { id: 'chassis_l663', canonical: 'L663', aliases: ['l663'] },
  { id: 'chassis_991', canonical: '991', aliases: ['991'] },
  { id: 'chassis_992', canonical: '992', aliases: ['992'] },
  { id: 'chassis_970', canonical: '970', aliases: ['970'] },
  { id: 'chassis_971', canonical: '971', aliases: ['971'] },
  { id: 'chassis_f02', canonical: 'F02', aliases: ['f02'] },
  { id: 'chassis_g12', canonical: 'G12', aliases: ['g12'] },
  { id: 'chassis_g70', canonical: 'G70', aliases: ['g70'] },
  { id: 'chassis_lc200', canonical: 'LC200', aliases: ['lc200'] },
  { id: 'chassis_lc300', canonical: 'LC300', aliases: ['lc300'] },
  { id: 'chassis_y62', canonical: 'Y62', aliases: ['y62'] },

  // Brands & Models — Cadillac / Bentley / Maserati / Chevrolet / Others
  { id: 'cadillac', canonical: '凯迪拉克', aliases: ['凯迪拉克', '凯迪', 'cadillac'] },
  { id: 'escalade', canonical: '凯雷德', aliases: ['凯雷德', '开雷德', '凯莱德', 'escalade'] },
  { id: 'bentley', canonical: '宾利', aliases: ['宾利', '宾力', 'bentley'] },
  { id: 'continental', canonical: '欧陆', aliases: ['欧陆gt', '欧陆', '偶路', '欧路', 'gtc', 'continental'] },
  { id: 'bentayga', canonical: '添越', aliases: ['添越', '天越', 'bentayga'] },
  { id: 'bentley_flying_spur', canonical: '飞驰', aliases: ['宾利飞驰', 'flyingspur', 'flying spur', '飞驰'] },
  { id: 'maserati', canonical: '玛莎拉蒂', aliases: ['玛莎拉蒂', '玛莎', '马莎', '马萨', 'maserati'] },
  { id: 'levante', canonical: '莱万特', aliases: ['莱万特', '来万特', '赖万特', 'levante'] },
  { id: 'maserati_sedan', canonical: '玛莎拉蒂轿车', aliases: ['吉博力', '总裁', 'ghibli', 'quattroporte'] },
  { id: 'chevrolet', canonical: '雪佛兰', aliases: ['雪佛兰', 'chevrolet'] },
  { id: 'camaro', canonical: '科迈罗/大黄蜂', aliases: ['科迈罗', '科卖罗', '克迈罗', '大黄蜂', 'camaro', 'zl1'] },
  { id: 'corvette', canonical: '克尔维特', aliases: ['克尔维特', '科尔维特', '可尔维特', 'corvette', 'zr1', 'z06'] },
  { id: 'tank700', canonical: '坦克700', aliases: ['坦克700', '坦700', '坦克', 'tank700'] },
  { id: 'cybertruck', canonical: 'Cybertruck', aliases: ['cybertruck', '赛博皮卡', '赛博越野', '特斯拉皮卡', '赛博', '塞博'] },
  { id: 'tesla', canonical: '特斯拉', aliases: ['特斯拉', 'tesla'] },
  { id: 'audi', canonical: '奥迪', aliases: ['奥迪', 'audi'] },
  { id: 'audi_rs', canonical: '奥迪RS/运动', aliases: ['奥迪rs6', '奥迪rs7', '奥迪q8', '奥迪a7', 'rs6', 'rs7', 'r8', 'q8', 'a7'] },
  { id: 'ferrari', canonical: '法拉利', aliases: ['法拉利', '发拉利', 'ferrari'] },
  { id: 'ferrari_models', canonical: '法拉利跑车', aliases: ['法拉利488', '法拉利f8', '488', 'f8', '296', 'roma', '812'] },

  // Kits & Styles
  { id: 'amg', canonical: 'AMG套件', aliases: ['amg套件', 'amg包围', 'amg风格', 'g63包围', 'amg'] },
  { id: 'mansory', canonical: 'Mansory/曼索里', aliases: ['mansory', '曼索里', '满索里', '曼锁里', '慢索里', '迈莎锐', '麦莎锐', '迈沙锐', 'msy', 'msr'] },
  { id: 'topcar', canonical: 'TopCar', aliases: ['topcar', '托普卡', '拓普卡', '拖普卡'] },
  { id: 'brabus', canonical: '巴博斯/Brabus', aliases: ['巴博斯', '八博斯', '巴伯斯', '巴勃斯', 'brabus'] },
  { id: 'mulliner', canonical: '穆勒/Mulliner', aliases: ['穆勒', '慕勒', '木勒', 'mulliner'] },
  { id: 'art_kit', canonical: 'ART套件', aliases: ['art套件', 'art包围', 'art'] },
  { id: 'm_kit', canonical: 'M运动套件', aliases: ['m套', 'm运动', 'm套件', 'm包围'] },
  { id: 'hamann', canonical: 'Hamann/哈曼', aliases: ['hamann', '哈曼'] },
  { id: 'larte', canonical: 'Larte Design', aliases: ['larte design', 'lartedesign', 'larte', '拉特'] },
  { id: 'gts_kit', canonical: 'GTS/Turbo套件', aliases: ['gts套件', 'turbo套件', 'gts包围', 'gts'] },
  { id: 'maybach_kit', canonical: '迈巴赫套件', aliases: ['迈巴赫套件', '改迈巴赫', '直瀑'] },
  { id: 'techart', canonical: 'Techart/泰赫雅特', aliases: ['techart', '泰赫雅特'] },
  { id: 'novitec', canonical: 'Novitec/诺维特克', aliases: ['novitec', '诺维特克'] },
  { id: 'wald', canonical: 'Wald/瓦尔德', aliases: ['wald', '瓦尔德'] },
  { id: 'lumma', canonical: 'Lumma/虏曼', aliases: ['lumma', '虏曼'] },
  { id: 'urban_kit', canonical: 'Urban/Keyvany/1016', aliases: ['urban', 'keyvany', '1016'] },
  { id: 'akrapovic', canonical: '天蝎排气/Akrapovic', aliases: ['天蝎排气', '天蝎', 'akrapovic'] },
  { id: 'brembo', canonical: 'Brembo/布雷博', aliases: ['brembo', '布雷博', '大六活塞', '大八活塞'] },
  { id: 'forged_wheel_brand', canonical: 'BBS/HRE/Vossen锻造轮毂', aliases: ['bbs', 'hre', 'vossen'] },
  { id: 'black_warrior', canonical: '黑武士', aliases: ['黑武士', '黑曜', '暗夜黑', '全黑'] },
  { id: 'old_to_new', canonical: '老改新', aliases: ['老改新', '低升高', '低配升高配', '一代改二代'] },
  { id: 'carbon', canonical: '碳纤维', aliases: ['碳纤维', '碳纤', '干碳', '锻碳', '锻造碳', '碳布', '碳盖', 'carbon'] },

  // Parts & Views (split caliper/wheel, headlight/taillight, widebody/skirt, steering_wheel/seat/interior)
  { id: 'front_bumper', canonical: '前杠/前包围', aliases: ['前保险杠', '前杠总成', '前杠包围', '运动前杠', '前杠', '钱杠', '前扛', '前包围', '前保', '前唇', '前铲'] },
  { id: 'rear_bumper', canonical: '后杠/后唇/扩散器', aliases: ['后保险杠', '后杠总成', '后杠包围', '后杠', '候杠', '后包围', '后保', '后唇', '扩散器', '扰流板'] },
  { id: 'grille', canonical: '中网/格栅', aliases: ['直瀑中网', '进气格栅', '中网', '中往', '格栅', '鬼脸'] },
  { id: 'hood', canonical: '机盖/引擎盖', aliases: ['发动机盖', '引擎盖', '机盖', '鸡盖', '前盖'] },
  { id: 'caliper', canonical: '卡钳/刹车', aliases: ['刹车卡钳', '刹车盘', '卡钳', '刹车', '大六', '大八', '卡钱', '卡前'] },
  { id: 'wheel', canonical: '轮毂/轮圈', aliases: ['锻造轮毂', '大饼轮毂', '轮毂', '轮古', '轮鼓', '轮谷', '轮圈', '钢圈'] },
  { id: 'wing', canonical: '尾翼/顶翼', aliases: ['尾翼', '尾艺', '顶翼', '压尾', '扰流翼'] },
  { id: 'widebody', canonical: '宽体/轮眉', aliases: ['宽体轮眉', '宽体', '轮眉', '叶子板', '翼子板'] },
  { id: 'skirt', canonical: '侧裙/裙边', aliases: ['侧裙', '裙边'] },
  { id: 'headlight', canonical: '大灯/前大灯', aliases: ['几何多光束', '矩阵大灯', '激光大灯', '前大灯', '日行灯', '大灯'] },
  { id: 'taillight', canonical: '尾灯/后尾灯', aliases: ['贯穿尾灯', '后尾灯', '尾灯'] },
  { id: 'light', canonical: '车灯/灯具', aliases: ['车灯', '探照灯', '领航灯', '雾灯'] },
  { id: 'exhaust', canonical: '排气/尾喉', aliases: ['排气管', '排气', '尾喉', '四出'] },
  { id: 'steering_wheel', canonical: '方向盘', aliases: ['碳纤方向盘', '翻毛皮方向盘', '方向盘'] },
  { id: 'seat', canonical: '座椅', aliases: ['航空座椅', '头等舱', '座椅'] },
  { id: 'interior', canonical: '内饰/中控', aliases: ['内饰', '中控', '仪表台', '脚垫', '桃木'] },
  { id: 'mirror', canonical: '后视镜', aliases: ['概念版后视镜', '后视镜', '倒车镜', '牛角', '耳朵'] },
  { id: 'spare_cover', canonical: '备胎罩/小书包', aliases: ['备胎罩', '小书包', '书包'] },
  { id: 'running_board', canonical: '踏板/侧踏', aliases: ['电动踏板', '迎宾踏板', '侧踏', '踏板'] },
  { id: 'roof_gear', canonical: '车顶装备/顶灯/行李架', aliases: ['车顶灯', '行李架', '书包梯', '顶灯', '射灯', '爬梯'] },
  { id: 'suspension', canonical: '避震/低趴', aliases: ['避震', '绞牙', '气动', '低趴', '短簧'] },
  { id: 'wrap', canonical: '改色膜/车衣', aliases: ['改色膜', '哑光膜', '贴膜', '车衣', '拉花'] },
  { id: 'starlight', canonical: '星空顶', aliases: ['星空顶', '流星顶'] },
  { id: 'soft_close', canonical: '电吸门', aliases: ['电吸门', '吸合门'] },
  { id: 'emblem', canonical: '车标/立标', aliases: ['发光标', '车标', '立标', '标'] },
  { id: 'before_after', canonical: '对比图/装车效果', aliases: ['改前改后', '装车效果', '对比图'] },
  { id: 'body_kit', canonical: '大包围/套件', aliases: ['全套大包围', '全套包围', '全车包围', '前后保险杠', '前后包围', '前后杠', '大包围', '包围', '套件'] },
  { id: 'standalone_part', canonical: '散件/未装车', aliases: ['散件', '三件', '拆件', '未装车', '裸件', '毛坯', '底漆', '配件'] },
  { id: 'front_view', canonical: '前脸', aliases: ['前脸', '车头', '正面'] },
  { id: 'rear_view', canonical: '车尾', aliases: ['车尾', '屁股', '尾部', '背面'] },
  { id: 'side_view', canonical: '侧身', aliases: ['侧身', '侧面'] },

  // Colors
  { id: 'black', canonical: '黑色', aliases: ['黑色', '哑光黑', '亮黑'] },
  { id: 'white', canonical: '白色', aliases: ['白色', '珍珠白'] },
  { id: 'gray', canonical: '灰色', aliases: ['灰色', '哑光灰', '水泥灰', '银灰'] },
  { id: 'silver', canonical: '银色', aliases: ['银色'] },
  { id: 'red', canonical: '红色', aliases: ['红色', '酒红'] },
  { id: 'blue', canonical: '蓝色', aliases: ['蓝色'] },
  { id: 'green', canonical: '绿色', aliases: ['绿色', '军绿'] },
  { id: 'yellow', canonical: '黄色', aliases: ['黄色'] },
  { id: 'two_tone', canonical: '双拼色', aliases: ['双拼', '双拼色'] },

  // Non-car categories (helpful for audit filtering)
  { id: 'screenshot', canonical: '截图', aliases: ['截图', '聊天截图', '收款', '转账', '地址', '订单'] },
  { id: 'private_photo', canonical: '生活照/人像', aliases: ['私照', '生活照', '人像', '家庭', '婴儿', '写真'] },
];

// Sub-model -> parent brand automatic propagation for buildItemSearchIndex
const MODEL_TO_BRAND = {
  // Mercedes
  g_class: 'mercedes', s_class: 'mercedes', e_class: 'mercedes', c_class: 'mercedes',
  glc: 'mercedes', gle: 'mercedes', gls: 'mercedes', cla: 'mercedes',
  v_class: 'mercedes', sprinter: 'mercedes', maybach: 'mercedes',
  // BMW
  bmw_7: 'bmw', bmw_3: 'bmw', bmw_5: 'bmw', bmw_x5: 'bmw', bmw_x6: 'bmw', bmw_x7: 'bmw', bmw_m: 'bmw',
  // Porsche
  porsche_911: 'porsche', panamera: 'porsche', cayenne: 'porsche', macan: 'porsche', taycan: 'porsche',
  // Land Rover
  range_rover: 'land_rover', range_rover_sport: 'land_rover', defender: 'land_rover',
  // Rolls-Royce
  cullinan: 'rolls_royce', wraith: 'rolls_royce', ghost: 'rolls_royce', phantom: 'rolls_royce',
  rr_spectre: 'rolls_royce', rr_dawn: 'rolls_royce',
  // Lamborghini
  urus: 'lamborghini', lambo_huracan: 'lamborghini', lambo_aventador: 'lamborghini',
  // Toyota
  sienna: 'toyota', alphard: 'toyota', land_cruiser: 'toyota', prado: 'toyota', granvia: 'toyota',
  // Bentley
  continental: 'bentley', bentayga: 'bentley', bentley_flying_spur: 'bentley',
  // Maserati
  levante: 'maserati', maserati_sedan: 'maserati',
  // Chevrolet
  camaro: 'chevrolet', corvette: 'chevrolet',
  // Lexus
  lexus_is: 'lexus', lexus_lx: 'lexus', lm: 'lexus',
  // Cadillac
  escalade: 'cadillac',
  // Tesla / Audi / Ferrari
  cybertruck: 'tesla',
  audi_rs: 'audi',
  ferrari_models: 'ferrari',
};

// First-class chassis code -> parent model propagation
export const CHASSIS_TO_MODEL = {
  chassis_w463: 'g_class',
  chassis_w464: 'g_class',
  chassis_w465: 'g_class',
  chassis_w222: 's_class',
  chassis_w223: 's_class',
  chassis_w213: 'e_class',
  chassis_w214: 'e_class',
  chassis_w205: 'c_class',
  chassis_w206: 'c_class',
  chassis_w447: 'v_class',
  chassis_l405: 'range_rover',
  chassis_l460: 'range_rover',
  chassis_l494: 'range_rover_sport',
  chassis_l663: 'defender',
  chassis_991: 'porsche_911',
  chassis_992: 'porsche_911',
  chassis_970: 'panamera',
  chassis_971: 'panamera',
  chassis_f02: 'bmw_7',
  chassis_g12: 'bmw_7',
  chassis_g70: 'bmw_7',
  chassis_lc200: 'land_cruiser',
  chassis_lc300: 'land_cruiser',
  chassis_y62: 'patrol',
};

const CHASSIS_CONCEPT_IDS = new Set(Object.keys(CHASSIS_TO_MODEL));

const BRAND_MODEL_CONCEPT_IDS = new Set([
  ...Object.keys(MODEL_TO_BRAND),
  ...Object.values(MODEL_TO_BRAND),
  ...Object.keys(CHASSIS_TO_MODEL),
  'patrol', 'tank700',
]);

// Physical component / part concepts eligible for primary-subject focus & specificity ranking
const PART_CONCEPT_IDS = new Set([
  'front_bumper', 'rear_bumper', 'grille', 'hood', 'caliper', 'wheel',
  'wing', 'widebody', 'skirt', 'headlight', 'taillight', 'light',
  'exhaust', 'steering_wheel', 'seat', 'interior', 'mirror',
  'spare_cover', 'running_board', 'roof_gear', 'suspension',
  'wrap', 'starlight', 'soft_close', 'emblem',
]);

// Part concepts whose own name is an accessory/trim (so suffix guard shouldn't demote them)
const PART_ACCESSORY_EXEMPT = new Set([
  'emblem', 'headlight', 'taillight', 'light',
  'roof_gear', 'running_board', 'spare_cover', 'exhaust',
]);

// Sub-accessory suffixes indicating a minor trim/bolt-on rather than the primary bumper/hood/grille/wheel itself
const SUB_ACCESSORY_TAG_SUFFIX_RE =
  /(饰件|饰条|饰板|装饰板|装饰件|装饰盖|装饰|格栅|网罩|风口|进气口|日行灯|日间行车灯|转向灯|雾灯|灯组|灯罩|灯框|雷达|支架|螺丝|线束|卡扣|护杠|护板|防滑板|防护板|牛栏|防撞杠|防撞护杠|贴片|盖板|亮条|铭牌|徽标|大标|小标|标|盖|框)$/;
const SUB_ACCESSORY_PHRASE_RE =
  /(?:前保险杠|前杠|前包围|后保险杠|后杠|后包围|机盖|引擎盖|中网|轮毂|大灯)(?:led)?(?:饰件|饰条|饰板|装饰板|装饰件|装饰|格栅|网罩|风口|进气口|日行灯|日间行车灯|转向灯|雾灯|雷达|支架|护杠|护板|防滑板|防护板|贴片|盖板|亮条|铭牌|徽标|大标|小标|车标|灯框|牛栏|防撞|盖|框)/gi;
const GRILLE_SUB_ACCESSORY_SUFFIX_RE = /(大标|小标|车标|徽标|铭牌|标|饰条|饰板|饰件|亮条|卡扣|支架)$/;
const FULL_KIT_INDICATOR_RE = /(前后杠|前后包围|前后保险杠|全套包围|全套大包围|全车包围|大包围|全家福|包围套件|全套外观)/;

// Spoken filler words & suffixes in automotive Chinese queries (sorted longest-first for greedy stripping)
const QUERY_FILLER_WORDS = [
  '发一下', '找一下', '发几张', '效果图', '有没有', '给我', '发我', '来张', '发个', '看下', '帮忙', '帮我',
  '参考', '整车', '看看', '一下', '照片', '图片', '新款', '老款', '最新', '实拍', '效果', '案例', '样图',
  '改装', '装车', '上车', '风格', '全套', '原厂', '升级', '加装', '来个', '一张', '几张',
  '版', '图', '的', '改', '装', '款', '发',
].sort((a, b) => b.length - a.length);
const QUERY_FILLER_SET = new Set(QUERY_FILLER_WORDS);

function stripChineseFillers(seg) {
  let s = String(seg || '');
  let changed = true;
  while (changed && s) {
    changed = false;
    if (QUERY_FILLER_SET.has(s)) return '';
    for (const fw of QUERY_FILLER_WORDS) {
      if (s.startsWith(fw)) {
        s = s.slice(fw.length);
        changed = true;
        break;
      }
      if (s.endsWith(fw)) {
        s = s.slice(0, s.length - fw.length);
        changed = true;
        break;
      }
    }
  }
  return s;
}

const COLLATOR = new Intl.Collator('zh-CN-u-co-pinyin');

export function normalizeText(str) {
  return String(str || '')
    .normalize('NFKC')
    .toLowerCase()
    .replace(/[，。、；：！？（）()【】\[\]\/\\|·•\-_+,.;:!?'"`~]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

export function charToPinyin(ch) {
  if (CHAR_PY_OVERRIDES[ch]) return CHAR_PY_OVERRIDES[ch];
  if (!/[\u4e00-\u9fff]/.test(ch)) return ch.toLowerCase();
  let lo = 0;
  let hi = PINYIN_ANCHORS.length - 1;
  let ans = 0;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    if (COLLATOR.compare(PINYIN_ANCHORS[mid][1], ch) <= 0) {
      ans = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return PINYIN_ANCHORS[ans][0];
}

// Southern / Mandarin accent fuzzy folding: zh=z, ch=c, sh=s, l=n, ing=in, eng=en, ang=an
export function foldFuzzySyllable(syl) {
  let s = syl;
  if (s.startsWith('zh')) s = 'z' + s.slice(2);
  else if (s.startsWith('ch')) s = 'c' + s.slice(2);
  else if (s.startsWith('sh')) s = 's' + s.slice(2);
  else if (s.startsWith('l')) s = 'n' + s.slice(1);
  if (s.endsWith('ing')) s = s.slice(0, -1);
  else if (s.endsWith('eng')) s = s.slice(0, -1);
  else if (s.endsWith('ang')) s = s.slice(0, -1);
  return s;
}

export function textToPhonetic(str) {
  const norm = normalizeText(str);
  const syllables = [];
  const fuzzySyllables = [];
  const initials = [];
  let buf = '';
  const flushAscii = () => {
    if (!buf) return;
    syllables.push(buf);
    fuzzySyllables.push(buf);
    initials.push(buf[0]);
    buf = '';
  };
  for (const ch of norm) {
    if (/[\u4e00-\u9fff]/.test(ch)) {
      flushAscii();
      const py = charToPinyin(ch);
      syllables.push(py);
      fuzzySyllables.push(foldFuzzySyllable(py));
      initials.push(py[0] || '');
    } else if (/[a-z0-9]/.test(ch)) {
      buf += ch;
    } else {
      flushAscii();
    }
  }
  flushAscii();
  return {
    fullPy: syllables.join(' '),
    fullPyCompact: syllables.join(''),
    fuzzyPy: fuzzySyllables.join(' '),
    fuzzyPyCompact: fuzzySyllables.join(''),
    initials: initials.join(''),
  };
}

// Precompute alias index sorted longest-first for greedy mixed-script & phonetic extraction
const ALIAS_ENTRIES = [];
for (const c of DOMAIN_CONCEPTS) {
  const isChassisConcept = CHASSIS_CONCEPT_IDS.has(c.id);
  for (const rawAlias of c.aliases) {
    const alias = normalizeText(rawAlias).replace(/\s+/g, '');
    if (!alias) continue;
    const isChinese = /[\u4e00-\u9fff]/.test(alias);
    const phon = textToPhonetic(alias);
    const isPureNumChassis = isChassisConcept && /^\d{3,4}$/.test(alias);
    const isShortAscii = !isChinese && alias.length <= 3;
    let boundaryRe = null;
    if (isPureNumChassis) {
      // Guard pure-digit chassis codes (e.g. 463/464/971) against prices/phone/room numbers, while allowing 971topcar / 464amg!
      const extraBlock = alias === '463' ? 'a' : '';
      boundaryRe = new RegExp(`(?<![a-z0-9¥￥第尾房门楼栋室号])${alias}(?![0-9${extraBlock}元块米万千百号楼室层点分秒%％])`, 'g');
    } else if (isChassisConcept) {
      // Guard alphanumeric chassis codes against digit suffixes and w463 vs w463a, while allowing w464amg / w464brabus!
      const extraBlock = alias === 'w463' ? 'a' : '';
      boundaryRe = new RegExp(`(?<![a-z0-9])${alias}(?![0-9${extraBlock}])`, 'g');
    } else if (isShortAscii) {
      if (/^[a-z]+$/.test(alias)) {
        boundaryRe = new RegExp(`(?<![a-z])${alias}(?![a-z])`, 'g');
      } else {
        boundaryRe = new RegExp(`(?<![a-z0-9])${alias}(?![a-z0-9])`, 'g');
      }
    } else if (alias === '标') {
      // Guard single-char '标' so it does not false-match '标准/标签/目标/坐标/指标'
      boundaryRe = /(?<![目图指坐])标(?![准签题点])/g;
    }
    ALIAS_ENTRIES.push({
      conceptId: c.id,
      canonical: c.canonical,
      alias,
      isChinese,
      isChassisConcept,
      isPureNumChassis,
      boundaryRe,
      fullCompact: phon.fullPyCompact,
      fuzzyCompact: phon.fuzzyPyCompact,
      len: alias.length,
    });
  }
}
ALIAS_ENTRIES.sort((a, b) => b.len - a.len);

const CHASSIS_ALIAS_TO_ID = new Map();
for (const e of ALIAS_ENTRIES) {
  if (e.isChassisConcept) CHASSIS_ALIAS_TO_ID.set(e.alias, e.conceptId);
}

const CONCEPT_BY_ID = new Map(DOMAIN_CONCEPTS.map((c) => [c.id, c]));

// Split mixed Chinese / English / Number text into clean segments
export function splitMixedSegments(str) {
  const norm = normalizeText(str);
  if (!norm) return [];
  const out = [];
  for (const piece of norm.split(' ')) {
    if (!piece) continue;
    // Separate boundaries between CJK, Latin letters, and Digits
    const matches = piece.match(/[\u4e00-\u9fff]+|[a-z]+|[0-9]+/g);
    if (matches) out.push(...matches);
  }
  return out;
}

// Detect slash/enumeration OR-groups between sibling chassis codes of the same model (e.g. "w463/464", "463/464", "w222/223")
function detectChassisOrGroups(rawQuery) {
  const nfkcLower = String(rawQuery || '').normalize('NFKC').toLowerCase();
  const groups = [];
  const slashRe = /([a-z0-9]{2,6}(?:\s*[\/、|]\s*[a-z0-9]{2,6})+)/g;
  let m;
  while ((m = slashRe.exec(nfkcLower)) !== null) {
    const tokens = m[1].split(/\s*[\/、|]\s*/).filter(Boolean);
    const ids = [];
    for (const tok of tokens) {
      const cid = CHASSIS_ALIAS_TO_ID.get(tok);
      if (cid && !ids.includes(cid)) ids.push(cid);
    }
    if (ids.length >= 2) {
      const parentModel = CHASSIS_TO_MODEL[ids[0]];
      if (parentModel && ids.every((id) => CHASSIS_TO_MODEL[id] === parentModel)) {
        groups.push(ids);
      }
    }
  }
  return groups;
}

// Parse a user query into matched domain concepts + chassis OR-groups + residual fuzzy tokens + explainable rewrites
export function parseQuery(rawQuery) {
  const clean = normalizeText(rawQuery);
  if (!clean) return { concepts: [], orGroups: [], residuals: [], notes: [] };

  const orGroups = detectChassisOrGroups(rawQuery);
  const matchedConcepts = new Map(); // conceptId -> { id, canonical, surface, matchType, isBareNumeric }
  let working = clean.replace(/\s+/g, ' ');

  // Step 1: Exact substring match on mixed/no-space input (longest alias first)
  const markMatch = (entry, rawSurface, matchType) => {
    if (!matchedConcepts.has(entry.conceptId)) {
      matchedConcepts.set(entry.conceptId, {
        id: entry.conceptId,
        canonical: entry.canonical,
        surface: rawSurface,
        matchType,
        isBareNumeric: Boolean(entry.isPureNumChassis),
      });
    }
  };

  for (const entry of ALIAS_ENTRIES) {
    if (entry.boundaryRe) {
      const re = new RegExp(entry.boundaryRe.source, 'g');
      if (re.test(working)) {
        markMatch(entry, entry.alias, entry.alias === normalizeText(entry.canonical) ? '精确' : '同义/简称');
        working = working.replace(re, ' ');
      }
    } else if (working.includes(entry.alias)) {
      markMatch(entry, entry.alias, entry.alias === normalizeText(entry.canonical) ? '精确' : '同义/错别字');
      working = working.split(entry.alias).join(' ');
    }
  }

  // Step 2: Phonetic (homophone + fuzzy accent) matching on remaining Chinese chunks (>=2 chars)
  const residualSegments = splitMixedSegments(working);
  const finalResiduals = [];

  for (let seg of residualSegments) {
    if (QUERY_FILLER_SET.has(seg)) continue;

    if (/^[\u4e00-\u9fff]+$/.test(seg)) {
      seg = stripChineseFillers(seg);
      if (!seg) continue;

      if (seg.length >= 2) {
        // Greedy phonetic scan across this Chinese chunk so e.g. "裤里难满索里钱杠" splits cleanly!
        let pos = 0;
        let leftover = '';
        const chars = [...seg];
        while (pos < chars.length) {
          let found = null;
          for (let end = Math.min(chars.length, pos + 5); end >= pos + 2; end--) {
            const sub = chars.slice(pos, end).join('');
            if (QUERY_FILLER_SET.has(sub)) continue;
            const subFuzzy = textToPhonetic(sub).fuzzyPyCompact;
            const hit = ALIAS_ENTRIES.find(
              (e) => e.isChinese && e.len >= 2 && e.fuzzyCompact === subFuzzy
            );
            if (hit) {
              found = { hit, sub, end };
              break;
            }
          }
          if (found) {
            if (leftover) {
              const trimmedLeft = stripChineseFillers(leftover);
              if (trimmedLeft) finalResiduals.push(trimmedLeft);
              leftover = '';
            }
            markMatch(found.hit, found.sub, '谐音纠错');
            pos = found.end;
          } else {
            leftover += chars[pos];
            pos++;
          }
        }
        if (leftover) {
          const trimmed = stripChineseFillers(leftover);
          if (trimmed) finalResiduals.push(trimmed);
        }
      } else {
        finalResiduals.push(seg);
      }
    } else {
      // Check if an ASCII/pinyin string (e.g. "kulinan" or "mansuoli" or "qiangang") matches a Chinese concept's full or fuzzy pinyin
      if (/^[a-z]{3,}$/.test(seg)) {
        const hit = ALIAS_ENTRIES.find((e) => e.isChinese && (e.fullCompact === seg || e.fuzzyCompact === seg));
        if (hit) {
          markMatch(hit, seg, '拼音匹配');
          continue;
        }
      }
      finalResiduals.push(seg);
    }
  }

  const concepts = [...matchedConcepts.values()];
  const activeConceptIds = new Set(concepts.map((c) => c.id));
  const validOrGroups = orGroups
    .map((g) => g.filter((id) => activeConceptIds.has(id)))
    .filter((g) => g.length >= 2);
  const notes = concepts.map((c) =>
    c.matchType === '精确' ? c.canonical : `${c.surface} → ${c.canonical}（${c.matchType}）`
  );
  return { concepts, orGroups: validOrGroups, residuals: finalResiduals, notes };
}

/**
 * Builds a clean, search-box-ready suggested query string from parsed concepts:
 * - Joins sibling slash-OR chassis groups with '/' (e.g. "W463/W464")
 * - Preserves chassis codes alongside model/parts (e.g. "奔驰G级 W463/W464 前杠")
 * - Removes redundant parent brand when sub-model already includes it (e.g. drops "奔驰" if "奔驰G级" present)
 */
export function buildSuggestedQuery(parsed) {
  if (!parsed || !Array.isArray(parsed.concepts) || parsed.concepts.length === 0) return '';
  const orGroups = Array.isArray(parsed.orGroups) ? parsed.orGroups : [];
  const conceptById = new Map(parsed.concepts.map((c) => [c.id, c]));
  const groupedIds = new Set();
  const groupByFirstId = new Map();
  for (const grp of orGroups) {
    const present = grp.filter((id) => conceptById.has(id));
    if (present.length >= 2) {
      groupByFirstId.set(present[0], present);
      for (const id of present) groupedIds.add(id);
    }
  }

  const rawEntries = [];
  const conceptPriority = (id) => {
    if (CHASSIS_CONCEPT_IDS.has(id)) return 2;
    if (BRAND_MODEL_CONCEPT_IDS.has(id)) return 1;
    if (PART_CONCEPT_IDS.has(id)) return 4;
    return 3;
  };
  for (const c of parsed.concepts) {
    if (groupedIds.has(c.id)) {
      const grp = groupByFirstId.get(c.id);
      if (grp) {
        rawEntries.push({
          term: grp.map((id) => conceptById.get(id).canonical.split('/')[0]).join('/'),
          pri: 2,
          idx: rawEntries.length,
        });
      }
      continue;
    }
    rawEntries.push({
      term: c.canonical.split('/')[0],
      pri: conceptPriority(c.id),
      idx: rawEntries.length,
    });
  }

  rawEntries.sort((a, b) => a.pri - b.pri || a.idx - b.idx);
  const rawTerms = rawEntries.map((e) => e.term);
  return rawTerms
    .filter((t, i) => !rawTerms.some((other, j) => j !== i && other.length > t.length && other.includes(t)))
    .join(' ');
}

function escapeRegExpSafe(str) {
  return String(str).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function stripBlockedFromText(text, blockedList) {
  let out = String(text || '');
  if (!out || blockedList.length === 0) return out;
  for (const b of blockedList) {
    if (!b.raw) continue;
    try {
      const re = new RegExp(escapeRegExpSafe(b.raw), 'gi');
      out = out.replace(re, ' ');
    } catch {}
    if (b.norm && b.norm !== b.raw.toLowerCase()) {
      try {
        const re2 = new RegExp(escapeRegExpSafe(b.norm), 'gi');
        out = out.replace(re2, ' ');
      } catch {}
    }
  }
  return out;
}

function detectConceptsInText(joinedText, compactText) {
  const set = new Set();
  if (!joinedText && !compactText) return set;
  for (const entry of ALIAS_ENTRIES) {
    if (entry.boundaryRe) {
      const re = new RegExp(entry.boundaryRe.source);
      if (re.test(joinedText)) set.add(entry.conceptId);
    } else if (compactText.includes(entry.alias)) {
      set.add(entry.conceptId);
    }
  }
  // Propagate chassis -> parent model -> parent brand & headlight/taillight -> light
  for (const cid of [...set]) {
    const modelId = CHASSIS_TO_MODEL[cid];
    if (modelId) set.add(modelId);
  }
  for (const cid of [...set]) {
    if (MODEL_TO_BRAND[cid]) set.add(MODEL_TO_BRAND[cid]);
  }
  if (set.has('headlight') || set.has('taillight')) {
    set.add('light');
  }
  return set;
}

function detectPartConceptsInTag(tagText) {
  const norm = normalizeText(tagText);
  const compact = norm.replace(/\s+/g, '');
  const all = new Set();
  const clean = new Set();
  if (!compact) return { all, clean };
  const detected = detectConceptsInText(norm, compact);
  const isSubAccTag = SUB_ACCESSORY_TAG_SUFFIX_RE.test(compact);
  const isGrilleSubAcc = GRILLE_SUB_ACCESSORY_SUFFIX_RE.test(compact);
  for (const cid of detected) {
    if (!PART_CONCEPT_IDS.has(cid)) continue;
    all.add(cid);
    if (cid === 'grille') {
      if (!isGrilleSubAcc) clean.add(cid);
    } else if (!isSubAccTag || PART_ACCESSORY_EXEMPT.has(cid)) {
      clean.add(cid);
    }
  }
  return { all, clean };
}

function detectPartConceptsInSummary(text) {
  const norm = normalizeText(text);
  const compact = norm.replace(/\s+/g, '');
  const all = new Set();
  const clean = new Set();
  if (!compact) return { all, clean };
  for (const cid of detectConceptsInText(norm, compact)) {
    if (PART_CONCEPT_IDS.has(cid)) all.add(cid);
  }
  const stripped = String(text || '').replace(SUB_ACCESSORY_PHRASE_RE, ' ');
  const sNorm = normalizeText(stripped);
  const sCompact = sNorm.replace(/\s+/g, '');
  for (const cid of detectConceptsInText(sNorm, sCompact)) {
    if (!PART_CONCEPT_IDS.has(cid)) continue;
    clean.add(cid);
  }
  // Accessory-exempt concepts (e.g. headlight, emblem) should remain clean even if stripped
  for (const cid of all) {
    if (PART_ACCESSORY_EXEMPT.has(cid)) clean.add(cid);
  }
  return { all, clean };
}

// Build a compact search index for one item (works on pilot items or Stage-2/V3 DB records)
export function buildItemSearchIndex(item) {
  const ai = item.ai || item;
  const rawBlocked = Array.isArray(item.blocked_tags)
    ? item.blocked_tags
    : Array.isArray(ai.blocked_tags)
      ? ai.blocked_tags
      : [];
  const blockedNormSet = new Set();
  const blockedList = [];
  for (const raw of rawBlocked) {
    const s = String(raw || '').trim();
    if (!s) continue;
    const norm = normalizeText(s);
    const compact = norm.replace(/\s+/g, '');
    if (compact) {
      blockedNormSet.add(compact);
      blockedList.push({ raw: s, norm, compact });
    }
  }
  // Sort longest first so multi-char blocked tags strip cleanly before shorter ones
  blockedList.sort((a, b) => b.compact.length - a.compact.length);

  const isBlockedTerm = (val) => {
    const compact = normalizeText(val).replace(/\s+/g, '');
    if (!compact) return false;
    return blockedNormSet.has(compact);
  };

  const filterField = (val) => {
    const s = String(val || '').trim();
    if (!s) return '';
    if (isBlockedTerm(s)) return '';
    return stripBlockedFromText(s, blockedList);
  };

  const filterList = (arr) => {
    if (!Array.isArray(arr)) return [];
    const out = [];
    for (const v of arr) {
      const s = String(v || '').trim();
      if (!s || isBlockedTerm(s)) continue;
      const cleaned = stripBlockedFromText(s, blockedList).trim();
      if (cleaned) out.push(cleaned);
    }
    return out;
  };

  const rawUserTags = Array.isArray(item.user_tags)
    ? item.user_tags
    : Array.isArray(ai.user_tags)
      ? ai.user_tags
      : [];
  const userTags = [];
  for (const raw of rawUserTags) {
    const s = String(raw || '').trim();
    if (!s) continue;
    const norm = normalizeText(s);
    const compact = norm.replace(/\s+/g, '');
    if (!compact) continue;
    userTags.push({
      raw: s,
      norm,
      compact,
      phon: textToPhonetic(norm),
    });
  }
  const userJoined = normalizeText(userTags.map((u) => u.raw).join(' '));
  const userCompact = userJoined.replace(/\s+/g, '');
  const userConceptSet = detectConceptsInText(userJoined, userCompact);

  const folderText = item.pool === 'classified' ? filterField(item.ground_truth_folder || item.folder || '') : '';
  const yearText = filterField(ai.generation_or_year || ai.year || '');
  const kitText = filterField(ai.kit_or_style || ai.kit || '');
  const summaryText = filterField(ai.summary_zh || ai.summary || '');
  const filteredParts = filterList(ai.part_or_view || ai.parts || []);

  const coreFields = [
    folderText,
    filterField(ai.brand || ''),
    filterField(ai.model || ''),
    yearText,
    kitText,
    filterField(ai.color || ''),
    ...filteredParts,
  ];
  const coreJoined = normalizeText(coreFields.join(' '));
  const coreCompact = coreJoined.replace(/\s+/g, '');
  const coreConceptSet = detectConceptsInText(coreJoined, coreCompact);
  for (const cid of userConceptSet) coreConceptSet.add(cid);

  const rawFields = [
    item.sample_id || '',
    ...coreFields,
    (ai.is_standalone_part || ai.standalone) ? '散件 未装车 配件' : '',
    summaryText,
    filterField(ai.reason || ''),
    filterField(ai.ocr_text || item.ocr_text || ''),
    ...filterList(ai.search_aliases || ai.aliases || []),
    ...userTags.map((u) => u.raw),
  ];
  const rawJoined = normalizeText(rawFields.join(' '));
  const rawCompact = rawJoined.replace(/\s+/g, '');
  const phon = textToPhonetic(rawJoined);

  const conceptSet = detectConceptsInText(rawJoined, rawCompact);
  for (const cid of userConceptSet) conceptSet.add(cid);
  if (ai.media_category === 'chat_screenshot' && !isBlockedTerm('截图')) conceptSet.add('screenshot');
  if (ai.media_category === 'private_or_portrait' && !isBlockedTerm('生活照')) conceptSet.add('private_photo');

  // Secondary year -> chassis inference for Mercedes G-Class when explicit chassis string is omitted
  if (conceptSet.has('g_class') && yearText) {
    const yNorm = yearText.toLowerCase();
    const isOldGenYear = /(199\d|200\d|201[0-8]|老款)/.test(yNorm);
    const isNewGenYear = /(2019|2020|2021|2022|2023|2024|19-24|19款\+|19-23)/.test(yNorm);
    const is2025Year = /(2025|25款)/.test(yNorm);
    if (isNewGenYear && !isOldGenYear) conceptSet.add('chassis_w464');
    if (isOldGenYear && !isNewGenYear) conceptSet.add('chassis_w463');
    if (is2025Year) conceptSet.add('chassis_w465');
  }

  // Primary-subject focus metadata across ordered parts[] + summary/kit/folder
  const part0Concepts = new Set();
  const cleanPart0Concepts = new Set();
  const cleanPart1Concepts = new Set();
  const cleanPartTailConcepts = new Set();
  const allPartsConcepts = new Set();

  filteredParts.forEach((pText, idxPos) => {
    const { all, clean } = detectPartConceptsInTag(pText);
    for (const cid of all) allPartsConcepts.add(cid);
    if (idxPos === 0) {
      for (const cid of all) part0Concepts.add(cid);
      for (const cid of clean) cleanPart0Concepts.add(cid);
    } else if (idxPos === 1) {
      for (const cid of clean) cleanPart1Concepts.add(cid);
    } else {
      for (const cid of clean) cleanPartTailConcepts.add(cid);
    }
  });
  const summaryRes = detectPartConceptsInSummary([folderText, kitText, summaryText].filter(Boolean).join(' '));
  const partsJoinedCompact = normalizeText(filteredParts.join(' ')).replace(/\s+/g, '');
  const summaryKitCompact = normalizeText([kitText, summaryText].join(' ')).replace(/\s+/g, '');
  const isFullKitItem = Boolean(
    FULL_KIT_INDICATOR_RE.test(partsJoinedCompact) ||
    FULL_KIT_INDICATOR_RE.test(summaryKitCompact) ||
    (allPartsConcepts.has('front_bumper') && allPartsConcepts.has('rear_bumper'))
  );

  return {
    rawJoined,
    rawCompact,
    coreJoined,
    coreCompact,
    coreConceptSet,
    userTags,
    userJoined,
    userCompact,
    userConceptSet,
    fullPy: phon.fullPy,
    fullPyCompact: phon.fullPyCompact,
    fuzzyPy: phon.fuzzyPy,
    fuzzyPyCompact: phon.fuzzyPyCompact,
    initials: phon.initials,
    conceptSet,
    part0Concepts,
    cleanPart0Concepts,
    cleanPart1Concepts,
    cleanPartTailConcepts,
    summaryAnyPartConcepts: summaryRes.all,
    summaryCleanPartConcepts: summaryRes.clean,
    isFullKitItem,
    partsCount: filteredParts.length,
  };
}

function getLogicalCondCount(parsed) {
  const orGroups = Array.isArray(parsed.orGroups) ? parsed.orGroups : [];
  const groupedIds = new Set();
  let groupCount = 0;
  for (const grp of orGroups) {
    if (Array.isArray(grp) && grp.length >= 2) {
      groupCount++;
      for (const id of grp) groupedIds.add(id);
    }
  }
  let ungroupedConcepts = 0;
  for (const c of parsed.concepts) {
    if (!groupedIds.has(c.id)) ungroupedConcepts++;
  }
  return groupCount + ungroupedConcepts + parsed.residuals.length;
}

function scoreSingleConcept(idx, c) {
  if (idx.userConceptSet && idx.userConceptSet.has(c.id)) {
    return { pts: (c.matchType === '精确' ? 35 : 30) + 65, reason: c.canonical + '(人工标签)' };
  }
  if (idx.coreConceptSet && idx.coreConceptSet.has(c.id)) {
    return { pts: c.matchType === '精确' ? 42 : 36, reason: c.canonical };
  }
  if (idx.conceptSet.has(c.id)) {
    return { pts: c.matchType === '精确' ? 32 : 28, reason: c.canonical };
  }
  // Fallback: check Chinese canonical phonetically in userTags first, then item (skip pure ASCII chassis codes!)
  const def = CONCEPT_BY_ID.get(c.id);
  const canonFuzzy = def && /[\u4e00-\u9fff]/.test(def.canonical)
    ? textToPhonetic(def.canonical).fuzzyPyCompact
    : '';
  const userHit = canonFuzzy.length >= 4 && Array.isArray(idx.userTags)
    && idx.userTags.some((u) => u.phon.fuzzyPyCompact.includes(canonFuzzy));
  if (userHit) {
    return { pts: 20 + 40, reason: c.canonical + '(人工标签近音)' };
  }
  if (canonFuzzy.length >= 4 && idx.fuzzyPyCompact.includes(canonFuzzy)) {
    return { pts: 20, reason: c.canonical + '(近音)' };
  }
  return null;
}

// Score one indexed item against a parsed query; returns null if not matched
export function scoreItemAgainstQuery(idx, parsed, opts = {}) {
  const relaxed = Boolean(opts && opts.relaxed);
  let score = 0;
  const reasons = [];
  let matchedCount = 0;
  const matchedConceptIds = new Set();
  const totalConds = getLogicalCondCount(parsed);

  const orGroups = Array.isArray(parsed.orGroups) ? parsed.orGroups : [];
  const conceptById = new Map(parsed.concepts.map((c) => [c.id, c]));
  const groupedIds = new Set();

  // 1A. Evaluate slash-OR sibling chassis groups (e.g. W463/W464 -> either matches; BOTH gets +30 combo bonus!)
  for (const grp of orGroups) {
    const members = grp.map((id) => conceptById.get(id)).filter(Boolean);
    if (members.length < 2) continue;
    for (const m of members) groupedIds.add(m.id);

    const hits = [];
    for (const m of members) {
      const h = scoreSingleConcept(idx, m);
      if (h) hits.push({ c: m, ...h });
    }
    if (hits.length > 0) {
      hits.sort((a, b) => b.pts - a.pts);
      score += hits[0].pts;
      if (hits.length >= 2) {
        score += 30;
        reasons.push(hits.map((h) => h.c.canonical).join('/') + '(双命中)');
      } else {
        reasons.push(hits[0].reason);
      }
      matchedCount++;
      for (const h of hits) matchedConceptIds.add(h.c.id);
    } else if (!relaxed) {
      return null;
    }
  }

  // 1B. Evaluate all standard AND concepts
  for (const c of parsed.concepts) {
    if (groupedIds.has(c.id)) continue;
    const h = scoreSingleConcept(idx, c);
    if (h) {
      score += h.pts;
      reasons.push(h.reason);
      matchedCount++;
      matchedConceptIds.add(c.id);
    } else if (!relaxed) {
      return null; // All explicit domain concepts in query must match (AND semantics)
    }
  }

  // 1C. Primary-subject focus & part specificity scoring (puts dedicated part shots far above tangential mentions!)
  const queriedParts = parsed.concepts.filter((c) => PART_CONCEPT_IDS.has(c.id) && matchedConceptIds.has(c.id));
  if (queriedParts.length > 0) {
    const wantsKitOrMultiPart =
      parsed.concepts.some((c) => c.id === 'body_kit' || c.id === 'before_after') ||
      queriedParts.length >= 2;
    for (const pc of queriedParts) {
      const cid = pc.id;
      const isUserTaggedPart = Boolean(idx.userConceptSet && idx.userConceptSet.has(cid));
      const isCleanP0 = isUserTaggedPart || Boolean(idx.cleanPart0Concepts && idx.cleanPart0Concepts.has(cid));
      const isAnyP0 = Boolean(idx.part0Concepts && idx.part0Concepts.has(cid));
      const isCleanP1 = Boolean(idx.cleanPart1Concepts && idx.cleanPart1Concepts.has(cid));
      const isCleanTail = Boolean(idx.cleanPartTailConcepts && idx.cleanPartTailConcepts.has(cid));
      const isCleanSummary = Boolean(idx.summaryCleanPartConcepts && idx.summaryCleanPartConcepts.has(cid));
      const isAnySummary = Boolean(idx.summaryAnyPartConcepts && idx.summaryAnyPartConcepts.has(cid));

      if (isCleanP0) {
        score += 50;
      } else if (isAnyP0) {
        score += 14;
      } else if (isCleanP1) {
        score += 20;
      } else if (isCleanTail) {
        score += 4;
      } else if (idx.part0Concepts && idx.part0Concepts.size > 0 && !isCleanSummary) {
        // Primary subject of the photo is a DIFFERENT major part and summary does not center on queried part
        score -= 40;
      }

      if (isCleanSummary) {
        score += 24;
      } else if (isAnySummary) {
        score += 8;
      }

      if (!wantsKitOrMultiPart) {
        if (!idx.isFullKitItem && (isCleanP0 || isCleanSummary)) {
          score += 20;
        }
        if (idx.partsCount > 0 && idx.partsCount <= 4 && (isCleanP0 || isCleanP1 || isCleanSummary)) {
          score += 6;
        }
      }
    }
  }

  for (const tok of parsed.residuals) {
    const tokPhon = textToPhonetic(tok);

    // 1. Check user_tags first (highest weight!)
    if (Array.isArray(idx.userTags) && idx.userTags.length > 0) {
      const exactUser = idx.userTags.some((u) => u.compact === tok);
      if (exactUser) {
        score += 28 + 65;
        reasons.push(tok + '(人工标签)');
        matchedCount++;
        continue;
      }
      const subUser = idx.userCompact && idx.userCompact.includes(tok);
      if (subUser) {
        score += 28 + 40;
        reasons.push(tok + '(人工标签)');
        matchedCount++;
        continue;
      }
      if (/[\u4e00-\u9fff]/.test(tok) && tokPhon.fuzzyPyCompact.length >= 3) {
        const phonUser = idx.userTags.some((u) => u.phon.fuzzyPyCompact.includes(tokPhon.fuzzyPyCompact));
        if (phonUser) {
          score += 22 + 40;
          reasons.push(tok + '(人工标签近音)');
          matchedCount++;
          continue;
        }
      }
    }

    // 2. Core fields exact match > general rawCompact match
    if (idx.coreCompact && idx.coreCompact.includes(tok)) {
      score += 34;
      reasons.push(tok);
      matchedCount++;
      continue;
    }
    if (idx.rawCompact.includes(tok)) {
      score += 26;
      reasons.push(tok);
      matchedCount++;
      continue;
    }

    if (/[\u4e00-\u9fff]/.test(tok)) {
      if (tokPhon.fullPyCompact.length >= 3 && idx.fullPyCompact.includes(tokPhon.fullPyCompact)) {
        score += 22;
        reasons.push(tok + '(同音)');
        matchedCount++;
        continue;
      }
      if (tokPhon.fuzzyPyCompact.length >= 3 && idx.fuzzyPyCompact.includes(tokPhon.fuzzyPyCompact)) {
        score += 18;
        reasons.push(tok + '(谐音)');
        matchedCount++;
        continue;
      }
      // Single-char fuzzy fallback only if exact char didn't hit
      if (tok.length === 1 && idx.fuzzyPy.split(' ').includes(tokPhon.fuzzyPy)) {
        score += 12;
        reasons.push(tok + '(同音字)');
        matchedCount++;
        continue;
      }
      if (!relaxed) return null;
    } else {
      // Pure latin or digits: check full pinyin / fuzzy pinyin / initials
      if (tok.length >= 2 && idx.fullPyCompact.includes(tok)) {
        score += 20;
        reasons.push(tok + '(拼音)');
        matchedCount++;
        continue;
      }
      if (tok.length >= 2 && idx.fuzzyPyCompact.includes(tok)) {
        score += 16;
        reasons.push(tok + '(近拼)');
        matchedCount++;
        continue;
      }
      if (/^[a-z]{2,6}$/.test(tok) && idx.initials.includes(tok)) {
        score += 14;
        reasons.push(tok + '(首字母)');
        matchedCount++;
        continue;
      }
      if (!relaxed) return null;
    }
  }

  const isFullMatch = matchedCount === totalConds;
  if (relaxed && totalConds > 0) {
    if (matchedCount === 0) return null;
    // Brand/model guard: if query mentions any brand/model/chassis concept, item must match at least one (or its parent model/brand)
    const queryBmConcepts = parsed.concepts.filter((c) => BRAND_MODEL_CONCEPT_IDS.has(c.id));
    if (queryBmConcepts.length > 0) {
      const hitBm = queryBmConcepts.some((c) => {
        if (matchedConceptIds.has(c.id)) return true;
        const parentModel = CHASSIS_TO_MODEL[c.id];
        if (parentModel && idx.conceptSet.has(parentModel)) return true;
        const parentBrand = MODEL_TO_BRAND[parentModel || c.id];
        return Boolean(parentBrand && idx.conceptSet.has(parentBrand));
      });
      if (!hitBm) return null;
    }
    if (matchedCount / totalConds < 0.5) return null;
    if (isFullMatch) score += 120;
  }

  return { score, reasons, matchedCount, totalCount: totalConds, isFullMatch };
}

/**
 * Two-tier search with soft fallback:
 * - Strict full matches always rank first (with +120 tier bonus).
 * - When a multi-condition query (logical conditions >= 2) has fewer than `minFullMatches` (default 5)
 *   strict full matches, supplements partial matches (ratio >= 0.5, brand/model guarded) strictly below full matches.
 */
export function searchWithSoftFallback(items, rawQuery, opts = {}) {
  const parsed = opts.parsed || parseQuery(rawQuery);
  const minFullMatches = opts.minFullMatches ?? 5;
  const getIdx = typeof opts.getIdx === 'function' ? opts.getIdx : (it) => it._idx || buildItemSearchIndex(it);
  const totalConds = getLogicalCondCount(parsed);

  const fullMatches = [];
  const fullSet = new Set();

  for (const item of items) {
    const idx = getIdx(item);
    const hit = scoreItemAgainstQuery(idx, parsed, { relaxed: false });
    if (hit) {
      fullMatches.push({
        item,
        score: hit.score + (totalConds >= 2 ? 120 : 0),
        reasons: hit.reasons,
        isFullMatch: true,
      });
      fullSet.add(item);
    }
  }

  const partialMatches = [];
  if (totalConds >= 2 && fullMatches.length < minFullMatches) {
    for (const item of items) {
      if (fullSet.has(item)) continue;
      const idx = getIdx(item);
      const hit = scoreItemAgainstQuery(idx, parsed, { relaxed: true });
      if (hit && !hit.isFullMatch) {
        partialMatches.push({
          item,
          score: hit.score,
          reasons: [...hit.reasons, '部分匹配'],
          isFullMatch: false,
        });
      }
    }
  }

  const cmp = (a, b) => b.score - a.score || (b.item.cap || '').localeCompare(a.item.cap || '');
  fullMatches.sort(cmp);
  partialMatches.sort(cmp);
  return { parsed, results: [...fullMatches, ...partialMatches] };
}
