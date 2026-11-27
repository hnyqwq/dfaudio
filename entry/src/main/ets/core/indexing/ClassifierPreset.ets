import { AudioCategory, AudioItem } from '../model/AudioItem';
import * as DF from './Classifier';

/** 分类规则预设：任意 zip 都能按某个预设的规则导入分类；默认 DF 预设 */
export interface ClassifierPreset {
  id: string;
  nameRes: Resource;
  describeRes: Resource;
  /** 对扫描出的条目应用分类与标签规则 */
  apply: (item: AudioItem) => AudioItem;
}

/** DF 预设：与 PC 版完全一致（分区/干员/活动/地图/皮肤/场景全套规则） */
const dfPreset: ClassifierPreset = {
  id: 'df',
  nameRes: $r('app.string.preset_df_name'),
  describeRes: $r('app.string.preset_df_desc'),
  apply: (item: AudioItem): AudioItem => DF.apply(item),
};

/**
 * 通用预设：不依赖 DF 命名规则的任意 zip。
 * 分类按 zip 内顶层目录名推断（voice/audio→语音，music/bgm→音乐，sfx→音效…），无标签。
 */
const genericPreset: ClassifierPreset = {
  id: 'generic',
  nameRes: $r('app.string.preset_generic_name'),
  describeRes: $r('app.string.preset_generic_desc'),
  apply: (item: AudioItem): AudioItem => {
    const pathLower = item.relPath.toLowerCase();
    const top = pathLower.split('/')[0];
    const any = (s: string): boolean => top.includes(s) || pathLower.includes(`/${s}/`);

    if (any('voice') || any('dialogue') || any('char')) item.category = AudioCategory.Voice;
    else if (any('music') || any('bgm') || any('song')) item.category = AudioCategory.Music;
    else if (any('sfx') || any('sound')) item.category = AudioCategory.Sfx;
    else if (any('ui') || any('hud')) item.category = AudioCategory.Ui;
    else if (any('amb') || any('ambient') || any('environment')) item.category = AudioCategory.Ambience;
    else item.category = AudioCategory.Other;

    // 子分类取前两级目录
    const segs = item.relPath.split('/');
    item.subCategory = segs.length >= 2 ? `${segs[0]}/${segs[1]}` : (segs[0] ?? '');
    item.operator = '';
    item.eventTag = '';
    item.mapTag = '';
    item.sideTag = '';
    item.skinTag = '';
    item.sceneTag = top;
    return item;
  },
};

export const PRESETS: ClassifierPreset[] = [dfPreset, genericPreset];

export function getPreset(id: string): ClassifierPreset {
  for (const p of PRESETS) {
    if (p.id === id) return p;
  }
  return dfPreset; // 默认 DF 预设
}
