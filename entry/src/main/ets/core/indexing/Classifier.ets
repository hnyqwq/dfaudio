import { AudioCategory, AudioItem } from '../model/AudioItem';

// 规则表 1:1 移植自 DFAudioStudio.Core/Indexing/Classifier.cs
const RX_OPERATOR = /(?:^|_)(?:Voice|Char|C|UI_C|Lobby_Character_C|Skin)(\d{3})(?:_|$)/i;
const RX_ANY_OPERATOR = /\b(?:Voice_)?([1-6]\d{2})_/i;
const RX_SUFFIX_CODE = /(?:^|_)([A-Z0-9]{2,8}\d[A-Z0-9]*|[A-Z]{3,8}_[a-z0-9]{2})(?:_|$)/;
const RX_SKILL_SFX = /^C\d{3}_/;

interface KvRule { key: string; tag: string; }

const EVENT_RULES: KvRule[] = [
  { key: 'ScndAnniversary', tag: '二周年' },
  { key: '2rd_Anniversary', tag: '二周年' },
  { key: 'Anniversary', tag: '周年庆' },
  { key: 'Musicfest', tag: '音乐节' },
  { key: 'musicfest', tag: '音乐节' },
  { key: 'NewYear', tag: '新年' },
  { key: 'Xmas', tag: '圣诞' },
  { key: 'Christmas', tag: '圣诞' },
  { key: 'MusicFest', tag: '音乐节' },
  { key: 'Birthday', tag: '生日' },
  { key: 'Ma1_', tag: 'Ma1' }, { key: 'Ma2_', tag: 'Ma2' }, { key: 'Ma3', tag: 'Ma3' },
  { key: 'Ma4', tag: 'Ma4' }, { key: 'Ma5', tag: 'Ma5' },
  { key: 'EasterEgg', tag: '彩蛋' },
  { key: 'Halloween', tag: '万圣节' },
  { key: 'Summer', tag: '夏日' },
  { key: 'Arknights', tag: '明日方舟联动' },
  { key: 'Pandora', tag: '潘多拉' },
];

const MAP_RULES: KvRule[] = [
  { key: 'AZ3', tag: 'AZ3核电园区' },
  { key: 'AZ5', tag: 'AZ5(NPP剧情)' },
  { key: 'NPP', tag: '核电站NPP' },
  { key: 'SpaceTransferStation', tag: '航天中转站' },
  { key: 'SpaceCenter', tag: '航天基地' },
  { key: 'PowerStation', tag: '发电站' },
  { key: 'SamirManor', tag: '萨米尔庄园' },
  { key: 'NavalBattle', tag: '海战' },
  { key: 'Monument', tag: '纪念碑' },
  { key: 'Collapse', tag: '崩塌' },
  { key: 'Derail', tag: '脱轨' },
  { key: 'Cracked', tag: '裂隙' },
  { key: 'Fault', tag: '断层' },
  { key: 'Crest', tag: '峰顶' },
  { key: 'Shafted', tag: '竖井' },
  { key: 'Retrowa', tag: 'Retrowa' },
  { key: 'Prison', tag: '潮汐监狱' },
  { key: 'Brakkesh', tag: '巴克什' },
  { key: 'Forest', tag: '森林' },
  { key: 'Dam', tag: '零号大坝' },
  { key: 'Island', tag: '海岛' },
  { key: 'Harbor', tag: '港口' },
];

const SIDE_RULES: KvRule[] = [
  { key: 'InHavvk', tag: '哈夫克·局内' },
  { key: 'OutHavvk', tag: '哈夫克·局外' },
  { key: 'Haavvk', tag: '哈夫克' },
  { key: 'GTI', tag: 'GTI' },
  { key: 'Ahsarahn', tag: '阿萨拉' },
  { key: 'Ahsarah', tag: '阿萨拉' },
];

const SCENE_RULES: KvRule[] = [
  { key: 'Entry_Select', tag: '选人入场' },
  { key: 'GameStart', tag: '对局开局' },
  { key: 'LoadingVideo', tag: '载入CG' },
  { key: 'Loading', tag: '载入界面' },
  { key: '_Intro', tag: '开场' },
  { key: 'Settlement', tag: '结算' },
  { key: 'MVP', tag: 'MVP展示' },
  { key: 'Lobby', tag: '大厅' },
  { key: 'QuickMsg', tag: '快捷消息' },
  { key: 'Marker', tag: '标记报点' },
  { key: 'Mark_', tag: '标记报点' },
  { key: 'Combat_Passive', tag: '战斗提示' },
  { key: 'Alert', tag: '战斗提示' },
  { key: 'Inform', tag: '战况通报' },
  { key: 'Skill', tag: '技能语音' },
  { key: 'Callin', tag: '呼叫支援' },
  { key: 'Evac', tag: '撤离' },
  { key: 'Death', tag: '阵亡' },
  { key: 'Cutscene', tag: '剧情过场' },
  { key: '_CG_', tag: '剧情过场' },
  { key: 'CS_', tag: '剧情过场' },
  { key: 'Cinematics', tag: '剧情过场' },
  { key: 'Radio', tag: '电台' },
  { key: 'Roulette', tag: '转盘活动' },
  { key: 'SeasonQuest', tag: '赛季任务' },
  { key: 'LiveOps', tag: '活动' },
  { key: 'Activity', tag: '活动' },
  { key: 'Inspect', tag: '检视' },
  { key: 'Fishing', tag: '钓鱼' },
  { key: 'Emote', tag: '表情动作' },
  { key: 'Gesture', tag: '表情动作' },
  { key: 'Breath', tag: '呼吸/喘息' },
  { key: 'Footstep', tag: '脚步' },
  { key: 'C4', tag: '爆破' },
  { key: 'Bomb', tag: '爆破' },
  { key: 'Defuse', tag: '爆破' },
  { key: 'RPS', tag: '小游戏' },
  { key: 'Unarmed', tag: '空手' },
  { key: 'InGame', tag: '局内通用' },
  { key: 'MP_', tag: '多人大厅' },
  { key: 'Amb_', tag: '环境氛围' },
  { key: 'AMB_', tag: '环境氛围' },
  { key: 'Object_', tag: '物件交互' },
  { key: 'Prop', tag: '物件交互' },
  { key: 'Wpn_', tag: '武器' },
  { key: 'Weapons_', tag: '武器' },
  { key: 'Vehicle', tag: '载具' },
  { key: 'UI_', tag: '界面' },
  { key: 'HUD', tag: '界面' },
  { key: 'Music', tag: '音乐' },
  { key: 'Vocie', tag: '角色台词' },
  { key: 'Voice', tag: '角色台词' },
];

const SKIN_KEYS: string[] = [
  'Yanzu', 'SkinA', 'SkinB', 'Outers', 'Cowboy', 'Outrage', 'Researcher',
  'BeyondTheStar', 'MadeOfFire', 'PosterGirl', 'SpotlightHunter', 'TheFear',
  'GotYou', 'Dawn', 'AnaisReborn', 'Claire', 'Nox', 'Zoya', 'Yukine', 'Sinea', 'Smee'
];

const VOICE_PREFIXES: string[] = [
  'Voice', 'Vocie', 'Lobby', 'NPC_', 'Emote_', 'Gesture_', 'Char_Voice', 'Dialogue', 'Subtitle'
];

const MUSIC_PREFIXES: string[] = ['Music_', 'Music', 'Radio_', 'DF_', 'BGM', 'Bgm', 'Song_'];

const SFX_PREFIXES: string[] = [
  'Footsteps', 'Footstep', 'Destruction', 'Destructible', 'Bullet', 'ShellBounce', 'Shell', 'Exp', 'Exp_',
  'Hit_', 'Impact', 'Impacts', 'Classes', 'Mvmnt', 'Movement', 'SOL_', 'Container', 'Door', 'Machine', 'Crocodile',
  'walk', 'Walk', 'Object_', 'Foley_', 'Prop', 'Wpn_', 'Weapons_', 'Vehicle_', 'Vehicles_', 'Char_', 'SFX_', 'Sfx_',
  'MP_', 'Item_', 'Ammo_', 'Explosion', 'Gear', 'Player_', 'Reload', 'Switch_', 'Glass', 'Metal', 'Wood', 'Water_',
  'Amb_SFX', 'Whoosh', 'UI_SFX', 'CS_', 'Ingame_', 'Emote_SFX', 'Musicfest_', 'Musicfest',
  'Melee', 'Ability', 'Football', 'Shark', 'Harmonica', 'Operation', 'Intro', 'DBWMissile',
  'Propeller', 'Rocket', 'Turret', 'Tank', 'Helicopter', 'Drone', 'Parachute', 'Zipline'
];

function startsAny(name: string, prefixes: string[]): boolean {
  const lower = name.toLowerCase();
  for (const p of prefixes) {
    if (lower.startsWith(p.toLowerCase())) return true;
  }
  return false;
}

function containsIgnoreCase(hay: string, needle: string): boolean {
  return hay.toLowerCase().includes(needle.toLowerCase());
}

/** 前两段作为子分类，例如 Voice_302 / Music_ScndAnniversary / AZ5_Cutscene */
export function subCategoryOf(fileName: string): string {
  const base = fileName.replace(/\.(wav|WAV)$/, '');
  const parts = base.split('_').filter(p => p.length > 0);
  if (parts.length === 0) return '';
  if (parts.length === 1) return parts[0];
  return parts[0] + '_' + parts[1];
}

export function categoryOf(fileName: string, relPath: string): [AudioCategory, string] {
  const lower = fileName.toLowerCase();
  const pathLower = relPath.toLowerCase().replace(/\\/g, '/');

  const isMusic = startsAny(fileName, MUSIC_PREFIXES)
    || lower.includes('_music') || lower.includes('music_')
    || lower.includes('bgm') || lower.includes('_song_')
    || pathLower.includes('/music/');

  const isVoice = startsAny(fileName, VOICE_PREFIXES)
    || containsIgnoreCase(fileName, '_Voice_')
    || pathLower.includes('/voice/');

  let cat: AudioCategory;
  if (isMusic && !startsWith(fileName, 'Musicfest')) cat = AudioCategory.Music;
  else if (isVoice) cat = AudioCategory.Voice;
  else if (lower.startsWith('amb_')) cat = AudioCategory.Ambience;
  else if (lower.startsWith('ui_') || lower.startsWith('hud_') || fileName.startsWith('Ingame_Inv')) cat = AudioCategory.Ui;
  else if (startsAny(fileName, SFX_PREFIXES) || RX_SKILL_SFX.test(fileName)) cat = AudioCategory.Sfx;
  else cat = AudioCategory.Other;

  return [cat, subCategoryOf(fileName)];
}

function startsWith(name: string, prefix: string): boolean {
  return name.toLowerCase().startsWith(prefix.toLowerCase());
}

export function operatorOf(fileName: string): string {
  let m = RX_OPERATOR.exec(fileName);
  if (m) return m[1];
  m = RX_ANY_OPERATOR.exec(fileName);
  if (m) return m[1];
  return '';
}

export function eventOf(fileName: string): string {
  for (const r of EVENT_RULES) {
    if (containsIgnoreCase(fileName, r.key)) return r.tag;
  }
  return '';
}

export function mapOf(fileName: string, relPath: string): string {
  const hay = fileName + '|' + relPath;
  for (const r of MAP_RULES) {
    if (containsIgnoreCase(hay, r.key)) return r.tag;
  }
  return '';
}

export function sideOf(fileName: string, relPath: string): string {
  const hay = fileName + '|' + relPath;
  for (const r of SIDE_RULES) {
    if (containsIgnoreCase(hay, r.key)) return r.tag;
  }
  return '';
}

export function sceneOf(fileName: string, relPath: string): string {
  const hay = fileName + '|' + relPath;
  for (const r of SCENE_RULES) {
    if (containsIgnoreCase(hay, r.key)) return r.tag;
  }
  return '';
}

export function skinOf(fileName: string): string {
  for (const k of SKIN_KEYS) {
    if (containsIgnoreCase(fileName, k)) return k;
  }
  // 形如 _7DL9D_gz / _AN252G_xl 的联动皮肤后缀
  const m = RX_SUFFIX_CODE.exec(fileName);
  if (m) {
    const code = m[1];
    if (!/^low$/i.test(code) && !/^high$/i.test(code)) return code;
  }
  return '';
}

/** 一次性算全部分类与标签 */
export function apply(item: AudioItem): AudioItem {
  const catSub = categoryOf(item.fileName, item.relPath);
  item.category = catSub[0];
  item.subCategory = catSub[1];
  item.operator = operatorOf(item.fileName);
  item.eventTag = eventOf(item.fileName);
  item.mapTag = mapOf(item.fileName, item.relPath);
  item.sideTag = sideOf(item.fileName, item.relPath);
  item.skinTag = skinOf(item.fileName);
  item.sceneTag = sceneOf(item.fileName, item.relPath);
  return item;
}
