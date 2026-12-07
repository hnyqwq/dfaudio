import { relationalStore } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AudioItem, TranscribeStatus, AudioCategory } from '../model/AudioItem';

const TABLE = 'items';
const DB_NAME = 'index.db';

/** 与 PC 版 index.db 对齐的 SQLite 索引库（WAL） */
export class IndexDb {
  private store: relationalStore.RdbStore | null = null;

  async init(context: Context): Promise<void> {
    const config: relationalStore.StoreConfig = {
      name: 'index.db',
      securityLevel: relationalStore.SecurityLevel.S1,
    };
    // WAL + 多线程并发
    this.store = await relationalStore.getRdbStore(context, config);
    await this.store.executeSql('PRAGMA journal_mode=WAL');
    await this.createSchema();
  }

  private async createSchema(): Promise<void> {
    const s = this.store;
    if (s === null) return;
    await s.executeSql(`CREATE TABLE IF NOT EXISTS ${TABLE} (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      Path TEXT NOT NULL UNIQUE,
      Root TEXT NOT NULL DEFAULT '',
      RelPath TEXT NOT NULL DEFAULT '',
      FileName TEXT NOT NULL DEFAULT '',
      Size INTEGER NOT NULL DEFAULT 0,
      Mtime INTEGER NOT NULL DEFAULT 0,
      Category INTEGER NOT NULL DEFAULT 0,
      SubCategory TEXT NOT NULL DEFAULT '',
      Operator TEXT NOT NULL DEFAULT '',
      EventTag TEXT NOT NULL DEFAULT '',
      MapTag TEXT NOT NULL DEFAULT '',
      SideTag TEXT NOT NULL DEFAULT '',
      SkinTag TEXT NOT NULL DEFAULT '',
      SceneTag TEXT NOT NULL DEFAULT '',
      DurationSec REAL NOT NULL DEFAULT 0,
      SampleRate INTEGER NOT NULL DEFAULT 0,
      Channels INTEGER NOT NULL DEFAULT 0,
      Status INTEGER NOT NULL DEFAULT 0,
      Text TEXT NOT NULL DEFAULT '',
      SegmentsJson TEXT NOT NULL DEFAULT '',
      UpdatedAt INTEGER NOT NULL DEFAULT 0
    )`);
    // PC 版踩过 O(n²) 坑的两个关键索引
    await s.executeSql(`CREATE INDEX IF NOT EXISTS ix_items_name_size ON ${TABLE}(FileName, Size)`);
    await s.executeSql(`CREATE INDEX IF NOT EXISTS ix_items_pick ON ${TABLE}(Category, Status, DurationSec)`);
    await s.executeSql(`CREATE INDEX IF NOT EXISTS ix_items_category ON ${TABLE}(Category)`);
    await s.executeSql(`CREATE INDEX IF NOT EXISTS ix_items_subcat ON ${TABLE}(SubCategory)`);
  }

  /** 内存载入全部已有文件状态（Path -> [Size, Mtime, SceneTag]），供扫描增量比较 */
  async loadFileStates(): Promise<Map<string, number[]>> {
    const known = new Map<string, number[]>();
    const s = this.store;
    if (s === null) return known;
    const rs = await s.querySql(`SELECT Path, Size, Mtime, SceneTag FROM ${TABLE}`);
    while (rs.goToNextRow()) {
      const path = rs.getString(rs.getColumnIndex('Path'));
      const size = rs.getLong(rs.getColumnIndex('Size'));
      const mtime = rs.getLong(rs.getColumnIndex('Mtime'));
      const sceneLen = rs.getString(rs.getColumnIndex('SceneTag')).length;
      known.set(path, [size, mtime, sceneLen]);
    }
    rs.close();
    return known;
  }

  /** 批量入库（增量 upsert：按 Path 唯一键） */
  async upsertBatch(batch: AudioItem[], now: number): Promise<void> {
    const s = this.store;
    if (s === null) return;
    if (batch.length === 0) return;
    await s.beginTransaction();
    try {
      for (const it of batch) {
        const sql = `INSERT OR REPLACE INTO ${TABLE}
          (Path, Root, RelPath, FileName, Size, Mtime, Category, SubCategory, Operator,
           EventTag, MapTag, SideTag, SkinTag, SceneTag, DurationSec, SampleRate, Channels,
           Status, Text, SegmentsJson, UpdatedAt)
          VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,
          COALESCE((SELECT Status FROM ${TABLE} WHERE Path=?),0),
          COALESCE((SELECT Text FROM ${TABLE} WHERE Path=?),''),
          COALESCE((SELECT SegmentsJson FROM ${TABLE} WHERE Path=?),''),?)`;
        await s.executeSql(sql, [
          it.path, it.root, it.relPath, it.fileName, it.size, it.mtime,
          it.category, it.subCategory, it.operator,
          it.eventTag, it.mapTag, it.sideTag, it.skinTag, it.sceneTag,
          it.durationSec, it.sampleRate, it.channels,
          it.path, it.path, it.path, now,
        ]);
      }
      await s.commit();
    } catch (e) {
      try {
        s.rollBack();
      } catch (re) {
        // 回滚失败不再掩盖原始错误
      }
      throw new Error(String(e));
    }
  }

  /** 导入会话：整批共用连接 + 预处理语句（配对规则三级命中） */
  async openImportSession(): Promise<ImportSession> {
    const s = this.store;
    if (s === null) throw new Error('数据库未初始化');
    return new ImportSession(s);
  }

  /** 按筛选条件查询（分区浏览） */
  async query(filter: BrowseFilter, limit: number, offset: number): Promise<AudioItem[]> {
    const s = this.store;
    if (s === null) return [];
    const where: string[] = [];
    const args: relationalStore.ValueType[] = [];
    if (filter.category !== null) {
      where.push('Category=?');
      args.push(filter.category);
    }
    if (filter.tag !== null && filter.tag.length > 0) {
      where.push('(SubCategory=? OR Operator=? OR EventTag=? OR MapTag=? OR SideTag=? OR SkinTag=? OR SceneTag=?)');
      args.push(filter.tag, filter.tag, filter.tag, filter.tag, filter.tag, filter.tag, filter.tag);
    }
    if (filter.search !== null && filter.search.length > 0) {
      where.push('(FileName LIKE ? OR Text LIKE ?)');
      args.push(`%${filter.search}%`, `%${filter.search}%`);
    }
    if (filter.onlyDone) {
      where.push('Status=?');
      args.push(TranscribeStatus.Done);
    }
    if (filter.subCategory !== null && filter.subCategory.length > 0) {
      where.push('SubCategory=?');
      args.push(filter.subCategory);
    }
    // 排序列白名单，防注入
    const sortMap = new Map<string, string>([
      ['name', 'FileName'],
      ['size', 'Size'],
      ['duration', 'DurationSec'],
    ]);
    const orderCol = sortMap.get(filter.sortBy) ?? 'FileName';
    const orderDir = filter.desc ? 'DESC' : 'ASC';
    const clause = where.length > 0 ? ' WHERE ' + where.join(' AND ') : '';
    const sql = `SELECT * FROM ${TABLE}${clause} ORDER BY ${orderCol} ${orderDir} LIMIT ? OFFSET ?`;
    args.push(limit, offset);
    const rs = await s.querySql(sql, args);
    const items: AudioItem[] = [];
    while (rs.goToNextRow()) {
      const it = new AudioItem();
      it.id = rs.getLong(rs.getColumnIndex('id'));
      it.path = rs.getString(rs.getColumnIndex('Path'));
      it.root = rs.getString(rs.getColumnIndex('Root'));
      it.relPath = rs.getString(rs.getColumnIndex('RelPath'));
      it.fileName = rs.getString(rs.getColumnIndex('FileName'));
      it.size = rs.getLong(rs.getColumnIndex('Size'));
      it.durationSec = rs.getDouble(rs.getColumnIndex('DurationSec'));
      it.category = rs.getLong(rs.getColumnIndex('Category')) as AudioCategory;
      it.subCategory = rs.getString(rs.getColumnIndex('SubCategory'));
      it.eventTag = rs.getString(rs.getColumnIndex('EventTag'));
      it.mapTag = rs.getString(rs.getColumnIndex('MapTag'));
      it.sideTag = rs.getString(rs.getColumnIndex('SideTag'));
      it.sceneTag = rs.getString(rs.getColumnIndex('SceneTag'));
      it.operator = rs.getString(rs.getColumnIndex('Operator'));
      it.status = rs.getLong(rs.getColumnIndex('Status')) as TranscribeStatus;
      it.text = rs.getString(rs.getColumnIndex('Text'));
      items.push(it);
    }
    rs.close();
    return items;
  }

  /** 查询某大类下的子分类列表（去重、按名称排序；category 为 null 时查全部） */
  async querySubCategories(category: number | null): Promise<string[]> {
    const s = this.store;
    if (s === null) return [];
    const rs = category === null
      ? await s.querySql(`SELECT DISTINCT SubCategory FROM ${TABLE} WHERE SubCategory != ''`)
      : await s.querySql(`SELECT DISTINCT SubCategory FROM ${TABLE} WHERE Category=? AND SubCategory != ''`,
        [category]);
    const out: string[] = [];
    while (rs.goToNextRow()) {
      const v = rs.getString(rs.getColumnIndex('SubCategory'));
      if (v.length > 0) out.push(v);
    }
    rs.close();
    out.sort();
    return out;
  }

  /** 标签筛选候选：事件/地图/阵营/场景标签去重合集（可按大类过滤） */
  async queryTags(category: number | null): Promise<string[]> {
    const s = this.store;
    if (s === null) return [];
    const catCond = category === null ? '' : 'Category=? AND ';
    const args: relationalStore.ValueType[] = category === null
      ? [] : [category, category, category, category];
    const rs = await s.querySql(
      `SELECT DISTINCT v FROM (
         SELECT EventTag AS v FROM ${TABLE} WHERE ${catCond}EventTag != ''
         UNION SELECT MapTag AS v FROM ${TABLE} WHERE ${catCond}MapTag != ''
         UNION SELECT SideTag AS v FROM ${TABLE} WHERE ${catCond}SideTag != ''
         UNION SELECT SceneTag AS v FROM ${TABLE} WHERE ${catCond}SceneTag != ''
       ) WHERE v != '' ORDER BY v`, args);
    const out: string[] = [];
    while (rs.goToNextRow()) {
      const v = rs.getString(rs.getColumnIndex('v'));
      if (v.length > 0) out.push(v);
    }
    rs.close();
    return out;
  }

  /** 分区统计（生成导航树用） */
  async countBy(column: string): Promise<Map<string, number>> {
    const out = new Map<string, number>();
    const s = this.store;
    if (s === null) return out;
    const allowed = ['Category', 'SubCategory', 'Operator', 'EventTag', 'MapTag', 'SideTag', 'SkinTag', 'SceneTag'];
    if (!allowed.includes(column)) return out;
    const rs = await s.querySql(
      `SELECT ${column} AS K, COUNT(*) AS C FROM ${TABLE} WHERE K != '' GROUP BY K ORDER BY C DESC`, []);
    while (rs.goToNextRow()) {
      out.set(rs.getString(rs.getColumnIndex('K')), rs.getLong(rs.getColumnIndex('C')));
    }
    rs.close();
    return out;
  }

  async totalCounts(): Promise<[number, number]> {
    const s = this.store;
    if (s === null) return [0, 0];
    const rs = await s.querySql(
      `SELECT COUNT(*) AS Total, SUM(CASE WHEN Status=${TranscribeStatus.Done} THEN 1 ELSE 0 END) AS Done FROM ${TABLE}`, []);
    let total = 0;
    let done = 0;
    if (rs.goToNextRow()) {
      total = rs.getLong(rs.getColumnIndex('Total'));
      done = rs.getLong(rs.getColumnIndex('Done'));
    }
    rs.close();
    return [total, done];
  }

  /** 全部已识别条目（导出用） */
  async queryAllDone(): Promise<AudioItem[]> {
    const s = this.store;
    if (s === null) return [];
    const rs = await s.querySql(
      `SELECT * FROM ${TABLE} WHERE Status=${TranscribeStatus.Done} AND Text != '' ORDER BY FileName`);
    const items: AudioItem[] = [];
    while (rs.goToNextRow()) {
      const it = new AudioItem();
      it.id = rs.getLong(rs.getColumnIndex('id'));
      it.path = rs.getString(rs.getColumnIndex('Path'));
      it.root = rs.getString(rs.getColumnIndex('Root'));
      it.relPath = rs.getString(rs.getColumnIndex('RelPath'));
      it.fileName = rs.getString(rs.getColumnIndex('FileName'));
      it.size = rs.getLong(rs.getColumnIndex('Size'));
      it.durationSec = rs.getDouble(rs.getColumnIndex('DurationSec'));
      it.category = rs.getLong(rs.getColumnIndex('Category')) as AudioCategory;
      it.subCategory = rs.getString(rs.getColumnIndex('SubCategory'));
      it.eventTag = rs.getString(rs.getColumnIndex('EventTag'));
      it.mapTag = rs.getString(rs.getColumnIndex('MapTag'));
      it.sideTag = rs.getString(rs.getColumnIndex('SideTag'));
      it.text = rs.getString(rs.getColumnIndex('Text'));
      it.segmentsJson = rs.getString(rs.getColumnIndex('SegmentsJson'));
      items.push(it);
    }
    rs.close();
    return items;
  }

  /** 待识别队列：语音+音乐、状态为待识别/失败，跳过时长小于阈值的碎片与跳过关键词（时长未知 0 的条目照常进队列）
   *  范围过滤：catOverride >= 0 时限定单个大类；zipRoot 非空时限定压缩包/来源目录 */
  async queryPending(limit: number, minDurationSec: number, catOverride: number = -1, zipRoot: string = ''): Promise<AudioItem[]> {
    const s = this.store;
    if (s === null) return [];
    const cats = catOverride >= 0 ? `${catOverride}` : `${AudioCategory.Voice}, ${AudioCategory.Music}`;
    const conds = zipRoot !== '' ? ' AND Root = ?' : '';
    const args: (number | string)[] = zipRoot !== '' ? [zipRoot, minDurationSec, limit] : [minDurationSec, limit];
    const rs = await s.querySql(
      `SELECT * FROM ${TABLE}
       WHERE Category IN (${cats})
         AND Status IN (${TranscribeStatus.Pending}, ${TranscribeStatus.Failed})
         AND (DurationSec >= ? OR DurationSec <= 0)${conds}
       ORDER BY id LIMIT ?`, args);
    const items: AudioItem[] = [];
    while (rs.goToNextRow()) {
      const it = new AudioItem();
      it.id = rs.getLong(rs.getColumnIndex('id'));
      it.path = rs.getString(rs.getColumnIndex('Path'));
      it.root = rs.getString(rs.getColumnIndex('Root'));
      it.relPath = rs.getString(rs.getColumnIndex('RelPath'));
      it.fileName = rs.getString(rs.getColumnIndex('FileName'));
      it.size = rs.getLong(rs.getColumnIndex('Size'));
      it.durationSec = rs.getDouble(rs.getColumnIndex('DurationSec'));
      it.category = rs.getLong(rs.getColumnIndex('Category')) as AudioCategory;
      it.text = rs.getString(rs.getColumnIndex('Text'));
      it.status = rs.getLong(rs.getColumnIndex('Status')) as TranscribeStatus;
      items.push(it);
    }
    rs.close();
    return items;
  }

  /** 待识别数量（剩余），范围过滤与 queryPending 一致 */
  async pendingCount(minDurationSec: number, catOverride: number = -1, zipRoot: string = ''): Promise<number> {
    const s = this.store;
    if (s === null) return 0;
    const cats = catOverride >= 0 ? `${catOverride}` : `${AudioCategory.Voice}, ${AudioCategory.Music}`;
    const conds = zipRoot !== '' ? ' AND Root = ?' : '';
    const args: (number | string)[] = zipRoot !== '' ? [zipRoot, minDurationSec] : [minDurationSec];
    const rs = await s.querySql(
      `SELECT COUNT(*) AS C FROM ${TABLE}
       WHERE Category IN (${cats})
         AND Status IN (${TranscribeStatus.Pending}, ${TranscribeStatus.Failed})
         AND DurationSec >= ?${conds}`, args);
    let n = 0;
    if (rs.goToNextRow()) n = rs.getLong(rs.getColumnIndex('C'));
    rs.close();
    return n;
  }

  /** 写识别结果：按 (FileName,Size) 同步全部同名同大小条目（Events/Media 双份互相同步） */
  async saveTranscription(item: AudioItem, text: string, segmentsJson: string, now: number): Promise<void> {
    const s = this.store;
    if (s === null) return;
    // 诊断埋点：确认按 (FileName,Size) 能匹配到行
    const cnt = await s.querySql(`SELECT COUNT(*) AS C FROM ${TABLE} WHERE FileName=? AND Size=?`,
      [item.fileName, item.size]);
    let matched = 0;
    if (cnt.goToNextRow()) matched = cnt.getLong(cnt.getColumnIndex('C'));
    cnt.close();
    hilog.info(0x3200, 'DFAudio', '[识别] saveTranscription 匹配行数=%{public}d, 文本=%{public}d 字符', matched, text.length);
    await s.executeSql(
      `UPDATE ${TABLE} SET Text=?, SegmentsJson=?, Status=?, UpdatedAt=?
       WHERE FileName=? AND Size=?`,
      [text, segmentsJson, TranscribeStatus.Done, now, item.fileName, item.size]);
  }

  /** 标记状态（失败/跳过） */
  async setStatus(id: number, status: TranscribeStatus, now: number): Promise<void> {
    const s = this.store;
    if (s === null) return;
    await s.executeSql(`UPDATE ${TABLE} SET Status=?, UpdatedAt=? WHERE id=?`, [status, now, id]);
  }

  /** 复位上次异常退出卡在「识别中」的条目 */
  async resetRunning(): Promise<void> {
    const s = this.store;
    if (s === null) return;
    await s.executeSql(
      `UPDATE ${TABLE} SET Status=${TranscribeStatus.Pending} WHERE Status=${TranscribeStatus.Running}`);
  }

  /** 把已识别但文本为空的条目重新排队（异常中断/识别失败被误标完成的条目），返回复位条数 */
  async resetEmpty(): Promise<number> {
    const s = this.store;
    if (s === null) return 0;
    const rs = await s.querySql(
      `SELECT COUNT(*) AS C FROM ${TABLE} WHERE Status=${TranscribeStatus.Done} AND (Text IS NULL OR Text='')`);
    let n = 0;
    if (rs.goToNextRow()) n = rs.getLong(rs.getColumnIndex('C'));
    rs.close();
    if (n === 0) return 0;
    await s.executeSql(
      `UPDATE ${TABLE} SET Status=${TranscribeStatus.Pending}, UpdatedAt=? ` +
      `WHERE Status=${TranscribeStatus.Done} AND (Text IS NULL OR Text='')`,
      [Math.floor(Date.now() / 1000)]);
    return n;
  }

  /** 已入库的全部 (FileName|Size) 集合：分卷 zip 跨包去重依据 */
  async loadNameSizeSet(): Promise<Set<string>> {
    const set = new Set<string>();
    const s = this.store;
    if (s === null) return set;
    const rs = await s.querySql(`SELECT FileName, Size FROM ${TABLE}`);
    while (rs.goToNextRow()) {
      set.add(`${rs.getString(rs.getColumnIndex('FileName'))}|${rs.getLong(rs.getColumnIndex('Size'))}`);
    }
    rs.close();
    return set;
  }

  async setKv(key: string, value: string): Promise<void> {
    const s = this.store;
    if (s === null) return;
    await s.executeSql(`CREATE TABLE IF NOT EXISTS kv (K TEXT PRIMARY KEY, V TEXT NOT NULL)`);
    await s.executeSql('INSERT OR REPLACE INTO kv (K, V) VALUES (?,?)', [key, value]);
  }

  /** 读取 kv 值（不存在返回空串） */
  async getKv(key: string): Promise<string> {
    const s = this.store;
    if (s === null) return '';
    const rs = await s.querySql(`SELECT V FROM kv WHERE K=?`, [key]);
    let v = '';
    if (rs.goToNextRow()) {
      v = rs.getString(rs.getColumnIndex('V'));
    }
    rs.close();
    return v;
  }

  /** 删除指定分卷（Root）入库的全部条目 */
  async deleteByRoot(root: string): Promise<void> {
    const s = this.store;
    if (s === null) return;
    await s.executeSql(`DELETE FROM ${TABLE} WHERE Root=?`, [root]);
  }
}

export interface BrowseFilter {
  category: AudioCategory | null;
  tag: string | null;
  /** 二级子分类精确过滤（空则不过滤） */
  subCategory: string | null;
  search: string | null;
  onlyDone: boolean;
  /** 排序列：name / size / duration（空则默认 name） */
  sortBy: string;
  /** 是否降序 */
  desc: boolean;
}

/**
 * 导入会话：与 PC 版 IndexDb.ImportSession 对齐。
 * 配对规则（Find）：
 *   1) FileName+Size 都有效 -> 命中所有同名同大小条目（Events/Media 双份都写）
 *   2) 只有 FileName（Size=0）-> 命中同名条目
 *   3) 都没有 -> Path 精确匹配（唯一索引）
 */
export class ImportSession {
  private db: relationalStore.RdbStore;
  private txId: number = -1;

  constructor(db: relationalStore.RdbStore) {
    this.db = db;
  }

  async open(): Promise<void> {
    // executeSql('BEGIN') 在部分设备上抛 801（Capability not support）。
    // 事务尽力而为：不支持时降级为无事务模式（预演只读无副作用；apply 退化为逐条自动提交）。
    try {
      this.txId = await this.db.beginTrans();
    } catch (e) {
      this.txId = -1;
    }
  }

  /** 返回 [id, text] 命中列表（三级配对规则） */
  async find(path: string, fileName: string, size: number): Promise<[number, string][]> {
    const hits: [number, string][] = [];
    if (!fileName && !path) return hits;

    if (fileName && size > 0) {
      // 1) FileName+Size 都有效 -> 命中所有同名同大小条目（Events/Media 双份都写）
      const rs = await this.db.querySql('SELECT id, Text FROM items WHERE FileName=? AND Size=?', [fileName, size]);
      while (rs.goToNextRow()) {
        hits.push([rs.getLong(rs.getColumnIndex('id')), rs.getString(rs.getColumnIndex('Text'))]);
      }
      rs.close();
    } else if (fileName) {
      // 2) 只有 FileName（Size=0）-> 命中同名条目
      const rs = await this.db.querySql('SELECT id, Text FROM items WHERE FileName=?', [fileName]);
      while (rs.goToNextRow()) {
        hits.push([rs.getLong(rs.getColumnIndex('id')), rs.getString(rs.getColumnIndex('Text'))]);
      }
      rs.close();
    } else {
      // 3) 都没有 -> Path 精确匹配（唯一索引）
      const rs = await this.db.querySql('SELECT id, Text FROM items WHERE Path=?', [path]);
      while (rs.goToNextRow()) {
        hits.push([rs.getLong(rs.getColumnIndex('id')), rs.getString(rs.getColumnIndex('Text'))]);
      }
      rs.close();
    }
    return hits;
  }

  async update(id: number, text: string, segmentsJson: string, now: number): Promise<boolean> {
    await this.db.executeSql(
      'UPDATE items SET Text=?, SegmentsJson=?, Status=?, UpdatedAt=? WHERE id=?',
      [text, segmentsJson, TranscribeStatus.Done, now, id]);
    return true;
  }

  async commit(): Promise<void> {
    await this.db.commit(this.txId);
    this.txId = -1;
  }

  async rollback(): Promise<void> {
    if (this.txId >= 0) {
      await this.db.rollback(this.txId);
      this.txId = -1;
    }
  }

  async close(): Promise<void> {
    // 语句句柄由 RdbStore 统一管理，无需单独关闭
  }
}
