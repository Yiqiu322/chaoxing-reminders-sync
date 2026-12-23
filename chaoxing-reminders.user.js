// ==UserScript==
// @name         学习通未提交作业同步到提醒事项
// @namespace    local.chaoxing.reminders.sync
// @version      3.0.0
// @description  作业列表变化时同步 macOS 提醒事项：新增未提交作业，已提交作业自动删除
// @match        https://mooc1-api.chaoxing.com/mooc-ans/mooc2/work/all-task*
// @match        https://mooc1-api.chaoxing.com/mooc2/work/all-task*
// @grant        GM_xmlhttpRequest
// @connect      127.0.0.1
// @run-at       document-idle
// ==/UserScript==

(() => {
  'use strict';

  const endpoint = 'http://127.0.0.1:__SYNC_PORT__/sync';
  const syncKey = '__CHAOXING_SYNC_KEY__';
  const maxPages = 30;
  const successfulFingerprints = new Set();
  const dueCache = new Map();
  let inFlight = false;
  let debounceTimer = 0;
  let retryTimer = 0;
  let queued = false;

  if (!/^[a-f0-9]{64}$/.test(syncKey)) {
    console.warn('[作业同步] 尚未配置同步密钥，请运行仓库中的安装脚本生成本地脚本。');
    return;
  }

  function parseDue(dueText) {
    const normalized = (dueText || '').replace(/^[^\d]*/, '');
    const duration = normalized.match(/^\s*(?:(\d+)\s*天)?\s*(?:(\d+)\s*小时)?\s*(?:(\d+)\s*分钟)?\s*(?:(\d+)\s*秒)?\s*$/);
    if (!duration || !duration[0].trim()) return '';
    const [, days = '0', hours = '0', minutes = '0', seconds = '0'] = duration;
    const milliseconds = (((Number(days) * 24 + Number(hours)) * 60 + Number(minutes)) * 60 + Number(seconds)) * 1000;
    if (!(milliseconds > 0)) return '';
    const due = new Date(Date.now() + milliseconds);
    due.setSeconds(0, 0);
    return due.toISOString();
  }

  function stableDue(workId, computedDue) {
    if (!computedDue) return '';
    const cached = dueCache.get(workId);
    if (!cached || Math.abs(Date.parse(cached) - Date.parse(computedDue)) > 20 * 60 * 1000) {
      dueCache.set(workId, computedDue);
      return computedDue;
    }
    return cached;
  }

  function extractRows(root, baseUrl) {
    return [...root.querySelectorAll('.bottomList li')]
      .map((row) => {
        const title = row.querySelector('.right-content > p')?.textContent?.trim() || '';
        const course = row.querySelector('.courseName')?.textContent?.trim() || '';
        const status = row.querySelector('.stuStatus')?.textContent?.trim() || '';
        const dueText = row.querySelector('.time')?.textContent?.trim() || '';
        const rawData = row.getAttribute('data') || '';
        let workId = '';
        try {
          workId = new URL(rawData, baseUrl).searchParams.get('workId') || '';
        } catch {}
        return { workId, title, course, status, dueAt: stableDue(workId, parseDue(dueText)) };
      })
      .filter((item) => item.workId && item.title && item.course && item.status);
  }

  function pageCount(root) {
    const numbers = [...root.querySelectorAll('.pageDiv li')]
      .map((node) => Number(node.textContent.trim()))
      .filter((value) => Number.isInteger(value) && value > 0);
    if (numbers.length) return Math.max(...numbers);
    for (const script of root.querySelectorAll('script')) {
      const match = script.textContent.match(/pageNum\s*:\s*(\d+)/);
      if (match) return Number(match[1]);
    }
    return 1;
  }

  function listUrl(pageNumber) {
    const url = new URL(location.href);
    url.searchParams.set('pageNum', String(pageNumber));
    return url.toString();
  }

  async function fetchPage(pageNumber) {
    const response = await fetch(listUrl(pageNumber), { credentials: 'same-origin', cache: 'no-store' });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const html = await response.text();
    return new DOMParser().parseFromString(html, 'text/html');
  }

  async function collectRows() {
    const filtered = Boolean(new URL(location.href).searchParams.get('search')?.trim());
    const first = await fetchPage(1);
    const total = pageCount(first);
    const rows = extractRows(first, location.href);
    let complete = rows.length > 0 && !filtered && total <= maxPages;
    for (let pageNumber = 2; pageNumber <= Math.min(total, maxPages); pageNumber += 1) {
      try {
        const page = await fetchPage(pageNumber);
        const pageRows = extractRows(page, location.href);
        if (!pageRows.length) complete = false;
        rows.push(...pageRows);
      } catch (error) {
        console.warn('[作业同步] 第 ' + pageNumber + ' 页读取失败', error.message);
        complete = false;
      }
    }
    const byId = new Map();
    for (const row of rows) if (!byId.has(row.workId)) byId.set(row.workId, row);
    const unique = [...byId.values()];
    const fingerprint = JSON.stringify(unique
      .map(({ workId, title, course, status, dueAt }) => [workId, title, course, status, dueAt ? Math.floor(Date.parse(dueAt) / 600000) : 0])
      .sort((a, b) => a[0].localeCompare(b[0])));
    return { rows: unique, complete, fingerprint };
  }

  function requestSync(payload) {
    return new Promise((resolve, reject) => {
      GM_xmlhttpRequest({
        method: 'POST',
        url: endpoint,
        headers: {
          'Content-Type': 'application/json',
          'X-Chaoxing-Sync-Key': syncKey,
        },
        data: JSON.stringify(payload),
        timeout: 120000,
        onload: (response) => {
          if (response.status < 200 || response.status >= 300) return reject(new Error(`HTTP ${response.status}`));
          try {
            const result = JSON.parse(response.responseText);
            if (!result.ok) return reject(new Error('sync rejected'));
            console.info('[作业同步] 已完成', {
              created: result.created,
              updated: result.updated,
              deleted: result.deleted,
              unchanged: result.unchanged,
              skipped: result.skipped,
              complete: result.complete,
            });
            resolve(result);
          } catch {
            reject(new Error('invalid sync response'));
          }
        },
        onerror: () => reject(new Error('local service unavailable')),
        ontimeout: () => reject(new Error('local service timeout')),
      });
    });
  }

  async function scanAndSync() {
    if (inFlight) {
      queued = true;
      return;
    }
    inFlight = true;
    try {
      const { rows, complete, fingerprint } = await collectRows();
      const cacheKey = fingerprint + (complete ? ':complete' : ':partial');
      if (successfulFingerprints.has(cacheKey)) return;
      await requestSync({ version: 2, complete, rows });
      successfulFingerprints.add(cacheKey);
      if (successfulFingerprints.size > 12) successfulFingerprints.delete(successfulFingerprints.values().next().value);
    } catch (error) {
      console.warn('[作业同步] 同步失败，将稍后重试', error.message);
      clearTimeout(retryTimer);
      retryTimer = setTimeout(() => scheduleScan(0), 15000);
    } finally {
      inFlight = false;
      if (queued) {
        queued = false;
        scheduleScan(250);
      }
    }
  }

  function scheduleScan(delay = 1200) {
    clearTimeout(debounceTimer);
    debounceTimer = setTimeout(scanAndSync, delay);
  }

  function isCountdownOnly(mutations) {
    return mutations.length > 0 && mutations.every((mutation) => {
      const node = mutation.target.nodeType === Node.ELEMENT_NODE ? mutation.target : mutation.target.parentElement;
      return Boolean(node?.closest?.('.time'));
    });
  }

  new MutationObserver((mutations) => {
    if (isCountdownOnly(mutations)) return;
    scheduleScan();
  }).observe(document.documentElement, { subtree: true, childList: true, characterData: true });

  scheduleScan(1500);
})();

