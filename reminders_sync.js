function run(argv) {
  const tasks = JSON.parse(argv[0]);
  const mapping = JSON.parse(argv[1]);
  const staleIds = JSON.parse(argv[2] || '[]');
  const reminders = Application('Reminders');
  const list = reminders.lists.byName('提醒');
  const counts = {created: 0, updated: 0, unchanged: 0, skipped: 0, deleted: 0};

  function taskName(item) {
    const course = item.course.trim().replace(/^《|》$/g, '').trim();
    return `${course}｜${item.title.trim()}`;
  }

  function findById(id) {
    try {
      const reminder = list.reminders.byId(id);
      return reminder.name() ? reminder : null;
    } catch (_) {
      return null;
    }
  }

  function locate(item, name) {
    const mappedId = mapping[item.workId];
    if (mappedId) {
      const mapped = findById(mappedId);
      if (mapped) return mapped;
    }
    const matches = list.reminders.whose({name})() || [];
    return matches.length === 1 ? matches[0] : matches.length === 0 ? null : 'ambiguous';
  }

  for (const workId of staleIds) {
    const mappedId = mapping[workId];
    if (!mappedId) continue;
    const reminder = findById(mappedId);
    if (reminder) reminders.delete(reminder);
    delete mapping[workId];
    counts.deleted += 1;
  }

  for (const item of tasks) {
    const name = taskName(item);
    const marker = `[chaoxing-work-id:${item.workId}]`;
    const dueDate = new Date(item.dueAt);
    if (!item.workId || !name || Number.isNaN(dueDate.getTime())) {
      counts.skipped += 1;
      continue;
    }

    let reminder = locate(item, name);
    if (reminder === 'ambiguous') {
      counts.skipped += 1;
      continue;
    }
    if (!reminder) {
      reminder = reminders.Reminder({name, body: marker, dueDate});
      list.reminders.push(reminder);
      const reminderId = reminder.id();
      if (!reminderId) throw new Error('created reminder has no identifier');
      mapping[item.workId] = reminderId;
      counts.created += 1;
      continue;
    }

    const oldName = reminder.name();
    const oldBody = reminder.body() || '';
    const oldDueDate = reminder.dueDate();
    let changed = false;
    if (oldName !== name) {
      reminder.name = name;
      changed = true;
    }
    if (!oldBody.includes(marker)) {
      reminder.body = `${oldBody.trim()}${oldBody.trim() ? '\n\n' : ''}${marker}`;
      changed = true;
    }
    const oldDueMs = oldDueDate ? new Date(oldDueDate).getTime() : NaN;
    if (!Number.isFinite(oldDueMs) || Math.abs(oldDueMs - dueDate.getTime()) > 30000) {
      reminder.dueDate = dueDate;
      changed = true;
    }
    const reminderId = reminder.id();
    if (reminderId) mapping[item.workId] = reminderId;
    counts[changed ? 'updated' : 'unchanged'] += 1;
  }

  return JSON.stringify({counts, mapping});
}

