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
  // Brands & Models
  { id: 'rolls_royce', canonical: '劳斯莱斯', aliases: ['劳斯莱斯', '大劳', '劳斯', 'rr', 'rolls', 'rollsroyce'] },
  { id: 'cullinan', canonical: '库里南', aliases: ['库里南', '裤里难', '苦力难', '古里南', '酷里南', 'cullinan', 'kln'] },
  { id: 'wraith', canonical: '魅影', aliases: ['魅影', '媚影', '美影', '妹影', 'wraith'] },
  { id: 'ghost', canonical: '古思特', aliases: ['古思特', '古斯特', '古斯', 'ghost'] },
  { id: 'phantom', canonical: '幻影', aliases: ['幻影', '换影', 'phantom'] },
  { id: 'lamborghini', canonical: '兰博基尼', aliases: ['兰博基尼', '兰博', '大牛', '小牛', '蛮牛', 'lamborghini', 'lambo'] },
  { id: 'urus', canonical: 'Urus', aliases: ['urus', '乌鲁斯', '乌路斯', '优路斯', '尤鲁斯', '兰博suv'] },
  { id: 'porsche', canonical: '保时捷', aliases: ['保时捷', '波子', '保时节', 'porsche'] },
  { id: 'panamera', canonical: '帕拉梅拉', aliases: ['帕拉梅拉', '帕拉美拉', '怕拉梅拉', '帕梅', '大帕', 'panamera', 'plml', '970', '971'] },
  { id: 'cayenne', canonical: '卡宴', aliases: ['卡宴', '卡燕', 'cayenne'] },
  { id: 'mercedes', canonical: '奔驰', aliases: ['奔驰', '大奔', 'benz', 'mercedes', 'amg'] },
  { id: 'g_class', canonical: '奔驰G级/大G', aliases: ['大g63', '大g500', '大g350', '大鸡63', '大g', '大鸡', '大机', '奔驰g', 'g级', 'g63', 'g500', 'g350', 'w463', 'w464', 'gclass'] },
  { id: 'v_class', canonical: '奔驰V级/威霆', aliases: ['v级', 'v260', '威霆', 'w447', '商务车', 'eqv'] },
  { id: 'sprinter', canonical: '斯宾特', aliases: ['斯宾特', '思宾特', '斯宾德', 'sprinter'] },
  { id: 'maybach', canonical: '迈巴赫', aliases: ['迈巴赫', '麦巴赫', '买巴赫', 'maybach', 's680', 'gls600'] },
  { id: 'bmw', canonical: '宝马', aliases: ['宝马', 'bmw'] },
  { id: 'bmw_7', canonical: '宝马7系', aliases: ['7系', '七系', '宝马7', '老7', '新7', 'f02', 'g12', 'g70', '760li'] },
  { id: 'land_rover', canonical: '路虎', aliases: ['路虎', '陆虎', 'landrover'] },
  { id: 'range_rover', canonical: '揽胜', aliases: ['揽胜', '揽胜行政', '路虎行政', '兰胜', '懒胜', '览胜', 'rangerover'] },
  { id: 'defender', canonical: '卫士', aliases: ['卫士', '威士', '未士', '路虎卫士', 'defender'] },
  { id: 'toyota', canonical: '丰田', aliases: ['丰田', 'toyota'] },
  { id: 'sienna', canonical: '赛那', aliases: ['赛那', '塞纳', '赛纳', '塞那', 'sienna'] },
  { id: 'lm', canonical: 'LM/雷尔法', aliases: ['lm', 'lm300', 'lm350', '雷尔法', '累尔法', 'lm套件'] },
  { id: 'alphard', canonical: '埃尔法/威尔法', aliases: ['埃尔法', '爱尔法', '艾尔法', '阿尔法', '威尔法', 'alphard', 'vellfire'] },
  { id: 'land_cruiser', canonical: '兰德酷路泽/陆巡', aliases: ['兰德酷路泽', '酷路泽', '陆巡', '陆地巡洋舰', 'lc200', 'lc300', 'landcruiser'] },
  { id: 'lexus', canonical: '雷克萨斯', aliases: ['雷克萨斯', '凌志', '雷车', 'lexus'] },
  { id: 'lexus_is', canonical: '雷克萨斯IS', aliases: ['雷克萨斯is', 'is250', 'is300', 'is350'] },
  { id: 'cadillac', canonical: '凯迪拉克', aliases: ['凯迪拉克', '凯迪', 'cadillac'] },
  { id: 'escalade', canonical: '凯雷德', aliases: ['凯雷德', '开雷德', '凯莱德', 'escalade'] },
  { id: 'bentley', canonical: '宾利', aliases: ['宾利', '宾力', 'bentley'] },
  { id: 'continental', canonical: '欧陆', aliases: ['欧陆', '偶路', '欧路', '欧陆gt', 'gtc', 'continental'] },
  { id: 'bentayga', canonical: '添越', aliases: ['添越', '天越', 'bentayga'] },
  { id: 'maserati', canonical: '玛莎拉蒂', aliases: ['玛莎拉蒂', '玛莎', '马莎', '马萨', 'maserati'] },
  { id: 'levante', canonical: '莱万特', aliases: ['莱万特', '来万特', '赖万特', 'levante'] },
  { id: 'chevrolet', canonical: '雪佛兰', aliases: ['雪佛兰', 'chevrolet'] },
  { id: 'camaro', canonical: '科迈罗/大黄蜂', aliases: ['科迈罗', '科卖罗', '克迈罗', '大黄蜂', 'camaro', 'zl1'] },
  { id: 'corvette', canonical: '克尔维特', aliases: ['克尔维特', '科尔维特', '可尔维特', 'corvette', 'zr1', 'z06'] },
  { id: 'tank700', canonical: '坦克700', aliases: ['坦克700', '坦700', '坦克', 'tank700'] },
  { id: 'cybertruck', canonical: 'Cybertruck', aliases: ['cybertruck', '赛博皮卡', '赛博', '塞博', '特斯拉皮卡', '赛博越野'] },
  { id: 'tesla', canonical: '特斯拉', aliases: ['特斯拉', 'tesla'] },
  { id: 'audi', canonical: '奥迪', aliases: ['奥迪', 'audi'] },
  { id: 'ferrari', canonical: '法拉利', aliases: ['法拉利', '发拉利', 'ferrari'] },

  // Kits & Styles
  { id: 'mansory', canonical: 'Mansory/曼索里', aliases: ['mansory', '曼索里', '满索里', '曼锁里', '慢索里', '迈莎锐', '麦莎锐', '迈沙锐', 'msy', 'msr'] },
  { id: 'topcar', canonical: 'TopCar', aliases: ['topcar', '托普卡', '拓普卡', '拖普卡'] },
  { id: 'brabus', canonical: '巴博斯/Brabus', aliases: ['巴博斯', '八博斯', '巴伯斯', '巴勃斯', 'brabus'] },
  { id: 'mulliner', canonical: '穆勒/Mulliner', aliases: ['穆勒', '慕勒', '木勒', 'mulliner'] },
  { id: 'art_kit', canonical: 'ART套件', aliases: ['art套件', 'art包围'] },
  { id: 'm_kit', canonical: 'M运动套件', aliases: ['m套', 'm运动', 'm套件', 'm包围'] },
  { id: 'black_warrior', canonical: '黑武士', aliases: ['黑武士', '黑曜', '暗夜黑', '全黑'] },
  { id: 'old_to_new', canonical: '老改新', aliases: ['老改新', '低升高', '低配升高配', '一代改二代'] },
  { id: 'carbon', canonical: '碳纤维', aliases: ['碳纤维', '碳纤', '干碳', '锻碳', '锻造碳', '碳布', '碳盖', 'carbon'] },

  // Parts & Views
  { id: 'front_bumper', canonical: '前杠/前包围', aliases: ['前杠', '钱杠', '前扛', '前包围', '前保', '前唇', '前铲'] },
  { id: 'rear_bumper', canonical: '后杠/后唇/扩散器', aliases: ['后杠', '候杠', '后包围', '后保', '后唇', '扩散器', '扰流板'] },
  { id: 'grille', canonical: '中网/格栅', aliases: ['中网', '中往', '格栅', '直瀑中网', '进气格栅', '鬼脸'] },
  { id: 'hood', canonical: '机盖/引擎盖', aliases: ['机盖', '鸡盖', '引擎盖', '发动机盖', '前盖'] },
  { id: 'wheel', canonical: '轮毂/卡钳', aliases: ['轮毂', '轮古', '轮鼓', '轮谷', '轮圈', '钢圈', '卡钳', '锻造轮毂'] },
  { id: 'wing', canonical: '尾翼/顶翼', aliases: ['尾翼', '尾艺', '顶翼', '压尾', '扰流翼'] },
  { id: 'skirt', canonical: '侧裙/宽体轮眉', aliases: ['侧裙', '宽体', '轮眉', '叶子板', '翼子板'] },
  { id: 'light', canonical: '大灯/尾灯', aliases: ['大灯', '尾灯', '车灯', '探照灯', '领航灯', '雾灯'] },
  { id: 'exhaust', canonical: '排气/尾喉', aliases: ['排气', '尾喉', '四出', '排气管'] },
  { id: 'interior', canonical: '内饰/座椅/方向盘', aliases: ['内饰', '座椅', '方向盘', '中控', '仪表台', '脚垫'] },
  { id: 'body_kit', canonical: '大包围/套件', aliases: ['大包围', '包围', '套件', '全套'] },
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
  for (const rawAlias of c.aliases) {
    const alias = normalizeText(rawAlias).replace(/\s+/g, '');
    if (!alias) continue;
    const isChinese = /[\u4e00-\u9fff]/.test(alias);
    const phon = textToPhonetic(alias);
    ALIAS_ENTRIES.push({
      conceptId: c.id,
      canonical: c.canonical,
      alias,
      isChinese,
      fullCompact: phon.fullPyCompact,
      fuzzyCompact: phon.fuzzyPyCompact,
      len: alias.length,
    });
  }
}
ALIAS_ENTRIES.sort((a, b) => b.len - a.len);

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

// Parse a user query into matched domain concepts + residual fuzzy tokens + explainable rewrites
export function parseQuery(rawQuery) {
  const clean = normalizeText(rawQuery);
  if (!clean) return { concepts: [], residuals: [], notes: [] };

  const matchedConcepts = new Map(); // conceptId -> { id, canonical, source, matchType }
  let working = clean.replace(/\s+/g, ' ');

  // Step 1: Exact substring match on mixed/no-space input (longest alias first)
  // Pad spaces around latin boundaries to prevent short english alias (e.g. 'lm', 'rr', 'is') matching inside other english words
  const markMatch = (entry, rawSurface, matchType) => {
    if (!matchedConcepts.has(entry.conceptId)) {
      matchedConcepts.set(entry.conceptId, {
        id: entry.conceptId,
        canonical: entry.canonical,
        surface: rawSurface,
        matchType,
      });
    }
  };

  for (const entry of ALIAS_ENTRIES) {
    if (!entry.isChinese && entry.alias.length <= 2) {
      // Short ascii alias must not match inside a longer ascii word (e.g. 'lm' inside 'film', 'rr' inside 'ferrari')
      const re = new RegExp(`(?<![a-z0-9])${entry.alias}(?![a-z0-9])`, 'g');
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
    // Strip common filler words in spoken Chinese queries
    if (['的', '改', '升级', '加装', '装', '款', '图', '图片', '照片', '发', '发一下', '给我', '看看', '一下'].includes(seg)) {
      continue;
    }

    if (/^[\u4e00-\u9fff]{2,}$/.test(seg)) {
      // Greedy phonetic scan across this Chinese chunk so e.g. "裤里难满索里钱杠" splits cleanly!
      let pos = 0;
      let leftover = '';
      const chars = [...seg];
      while (pos < chars.length) {
        let found = null;
        for (let end = Math.min(chars.length, pos + 5); end >= pos + 2; end--) {
          const sub = chars.slice(pos, end).join('');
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
            finalResiduals.push(leftover);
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
        // Strip single-char connector '改' if left at edge of leftover
        const trimmed = leftover.replace(/^[改的装]+|[改的装]+$/g, '');
        if (trimmed) finalResiduals.push(trimmed);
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
  const notes = concepts.map((c) =>
    c.matchType === '精确' ? c.canonical : `${c.surface} → ${c.canonical}（${c.matchType}）`
  );
  return { concepts, residuals: finalResiduals, notes };
}

// Build a compact search index for one item (works on pilot items or Stage-2 DB records)
export function buildItemSearchIndex(item) {
  const ai = item.ai || item;
  const rawFields = [
    item.sample_id || '',
    item.pool === 'classified' ? (item.ground_truth_folder || '') : '',
    ai.brand || '',
    ai.model || '',
    ai.generation_or_year || '',
    ai.kit_or_style || '',
    ai.color || '',
    ai.is_standalone_part ? '散件 未装车 配件' : '',
    ai.summary_zh || '',
    ai.reason || '',
    ...(ai.part_or_view || []),
    ...(ai.search_aliases || []),
  ];
  const rawJoined = normalizeText(rawFields.join(' '));
  const rawCompact = rawJoined.replace(/\s+/g, '');
  const phon = textToPhonetic(rawJoined);

  // Detect all domain concepts present in this item
  const conceptSet = new Set();
  for (const entry of ALIAS_ENTRIES) {
    if (!entry.isChinese && entry.alias.length <= 2) {
      const re = new RegExp(`(?<![a-z0-9])${entry.alias}(?![a-z0-9])`);
      if (re.test(rawJoined)) conceptSet.add(entry.conceptId);
    } else if (rawCompact.includes(entry.alias)) {
      conceptSet.add(entry.conceptId);
    }
  }
  if (ai.media_category === 'chat_screenshot') conceptSet.add('screenshot');
  if (ai.media_category === 'private_or_portrait') conceptSet.add('private_photo');

  return {
    rawJoined,
    rawCompact,
    fullPy: phon.fullPy,
    fullPyCompact: phon.fullPyCompact,
    fuzzyPy: phon.fuzzyPy,
    fuzzyPyCompact: phon.fuzzyPyCompact,
    initials: phon.initials,
    conceptSet,
  };
}

// Score one indexed item against a parsed query; returns null if not matched
export function scoreItemAgainstQuery(idx, parsed) {
  let score = 0;
  const reasons = [];

  for (const c of parsed.concepts) {
    if (idx.conceptSet.has(c.id)) {
      score += c.matchType === '精确' ? 35 : 30;
      reasons.push(c.canonical);
    } else {
      // Fallback: check canonical or aliases phonetically in item
      const def = CONCEPT_BY_ID.get(c.id);
      const canonFuzzy = textToPhonetic(def.canonical).fuzzyPyCompact;
      if (canonFuzzy.length >= 4 && idx.fuzzyPyCompact.includes(canonFuzzy)) {
        score += 20;
        reasons.push(c.canonical + '(近音)');
      } else {
        return null; // All explicit domain concepts in query must match (AND semantics)
      }
    }
  }

  for (const tok of parsed.residuals) {
    if (idx.rawCompact.includes(tok)) {
      score += 28;
      reasons.push(tok);
      continue;
    }
    const tokPhon = textToPhonetic(tok);
    if (/[\u4e00-\u9fff]/.test(tok)) {
      if (tokPhon.fullPyCompact.length >= 3 && idx.fullPyCompact.includes(tokPhon.fullPyCompact)) {
        score += 22;
        reasons.push(tok + '(同音)');
        continue;
      }
      if (tokPhon.fuzzyPyCompact.length >= 3 && idx.fuzzyPyCompact.includes(tokPhon.fuzzyPyCompact)) {
        score += 18;
        reasons.push(tok + '(谐音)');
        continue;
      }
      // Single-char fuzzy fallback only if exact char didn't hit
      if (tok.length === 1 && idx.fuzzyPy.split(' ').includes(tokPhon.fuzzyPy)) {
        score += 12;
        reasons.push(tok + '(同音字)');
        continue;
      }
      return null;
    } else {
      // Pure latin or digits: check full pinyin / fuzzy pinyin / initials
      if (tok.length >= 2 && idx.fullPyCompact.includes(tok)) {
        score += 20;
        reasons.push(tok + '(拼音)');
        continue;
      }
      if (tok.length >= 2 && idx.fuzzyPyCompact.includes(tok)) {
        score += 16;
        reasons.push(tok + '(近拼)');
        continue;
      }
      if (/^[a-z]{2,6}$/.test(tok) && idx.initials.includes(tok)) {
        score += 14;
        reasons.push(tok + '(首字母)');
        continue;
      }
      return null;
    }
  }

  return { score, reasons };
}
