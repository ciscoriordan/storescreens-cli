/* A measured layout component for Koubou HTML templates. */
window.laurelLayoutReady = (async () => {
  const config = JSON.parse(document.querySelector('#laurel-settings').textContent);
  const root = document.documentElement;
  const [width, height] = config.size;
  document.querySelector('main').classList.toggle('with-image', Boolean(document.querySelector('.main-image')));
  const gap = height * config.gap_pct / 100;
  const padding = Math.min(width, height) * config.padding_pct / 100;
  for (const [name, value] of Object.entries({
    background: config.background, color: config.color, font: config.font,
    padding: `${padding}px`, gap: `${gap}px`,
    'headline-size': `${Math.min(width * .06, height * .065)}px`,
    'subtitle-size': `${Math.min(width * .032, height * .035)}px`,
  })) root.style.setProperty(`--${name}`, value);
  await document.fonts.ready;
  await Promise.all([...document.images].map(image => image.decode()));
  const measure = document.createElement('canvas').getContext('2d');
  const errors = [];
  const badges = [];
  const rows = [];
  function preferredTextWidth(text, size, weight) {
    measure.font = `${weight} ${size}px ${config.font}`;
    return Math.max(0, ...text.split('\n').map(line => measure.measureText(line).width));
  }
  const px = (element, name, value) => element.style.setProperty(`--${name}`, `${value}px`);
  function fitBadge(item, cellWidth) {
    const {node, copy, settings: s} = item;
    const branchHeight = item.height * s.branch_scale;
    const branchWidth = branchHeight * 450 / 802;
    const inset = item.height * s.inset_pct / 100;
    const copyGap = item.height * .05;
    const leafGap = item.height * .025;
    const side = branchWidth - inset + leafGap;
    const badgeWidth = Math.min(cellWidth, Math.max(side * 2 + 1, item.textWidth + side * 2));
    const textWidth = badgeWidth - side * 2;
    node.style.width = `${badgeWidth}px`;
    node.style.height = `${Math.max(item.height, branchHeight)}px`;
    px(node, 'branch-width', branchWidth);
    px(node, 'branch-height', branchHeight);
    px(node, 'copy-gap', copyGap);
    copy.style.left = `${side}px`;
    copy.style.width = `${Math.max(1, textWidth)}px`;
    let scale = 1;
    // Prefer wrapping and row breaks to shrinking; fit within the open center of the leaves.
    let fitted = false;
    for (let step = 0; step <= 16; step++) {
      scale = 1 - step * .025;
      px(node, 'title-size', item.titleSize * scale);
      px(node, 'body-size', item.subtitleSize * scale);
      if (copy.scrollHeight <= item.height * .82 && copy.scrollWidth <= textWidth + 1) {
        fitted = true;
        break;
      }
    }
    const nodeHeight = Math.max(item.height, branchHeight);
    const contentX = badgeWidth * s.content_nudge.x_pct / 100;
    const contentY = nodeHeight * s.content_nudge.y_pct / 100;
    copy.style.top = `${(nodeHeight - copy.offsetHeight) / 2 + contentY}px`;
    copy.style.left = `${side + contentX}px`;
    node.style.transform = `translate(${badgeWidth * s.nudge.x_pct / 100}px, ${nodeHeight * s.nudge.y_pct / 100}px)`;
    if (textWidth < 1 || !fitted) errors.push(`${item.id}: text cannot fit at a readable size`);
  }
  for (const [index, s] of config.laurels.entries()) {
    const id = `laurel-${index + 1}`;
    const node = document.createElement('article');
    node.className = 'laurel-badge';
    node.dataset.kouId = id;
    node.dataset.kouRole = 'laurel';
    node.style.color = s.color;
    for (const side of ['left', 'right']) {
      const leaf = document.createElement('span');
      leaf.className = `laurel-branch ${side}`;
      leaf.setAttribute('aria-hidden', 'true');
      leaf.append(document.querySelector('#laurel-art').content.firstElementChild.cloneNode(true));
      node.append(leaf);
    }
    const copy = document.createElement('div');
    copy.className = 'laurel-copy';
    for (const role of ['title', 'subtitle']) {
      if (!s[role]) continue;
      const line = document.createElement('p');
      line.className = `laurel-${role}`;
      line.textContent = s[role];
      copy.append(line);
    }
    node.append(copy);
    document.querySelector(`[data-position="${s.position}"]`).append(node);
    const h = height * s.max_height_pct / 100;
    const titleSize = h * .235 * s.title_scale;
    const subtitleSize = h * .16 * s.subtitle_scale;
    const textWidth = Math.max(preferredTextWidth(s.title, titleSize, '700'),
                              preferredTextWidth(s.subtitle, subtitleSize, '400'));
    // Tightening the branches should not shift the text's grid slot. Reserve extra
    // width only when opening them outward, which can genuinely require another row.
    badges.push({id, node, copy, settings: s, height: h, titleSize, subtitleSize, textWidth,
                 fittingWidth: textWidth + 2 * (h * s.branch_scale * 450 / 802 - h * s.inset_pct / 100 + h * .025),
                 preferredWidth: textWidth + 2 * (h * s.branch_scale * 450 / 802 - h * Math.min(0, s.inset_pct) / 100 + h * .025)});
  }
  for (const row of document.querySelectorAll('.laurel-row')) {
    const items = badges.filter(item => item.node.parentElement === row);
    if (!items.length) continue;
    const available = row.clientWidth;
    let columns = Math.min(config.max_columns, items.length);
    while (columns > 1 && items.some(item => item.fittingWidth * .9 > (available - gap * (columns - 1)) / columns)) columns--;
    row.style.width = `${Math.min(available, Math.max(...items.map(item => item.preferredWidth)) * columns + gap * (columns - 1))}px`;
    row.style.gridTemplateColumns = `repeat(${columns * 2}, minmax(0, 1fr))`;
    items.forEach((item, index) => {
      const lastRow = Math.floor(index / columns) === Math.floor((items.length - 1) / columns);
      const remainder = items.length % columns;
      const start = index % columns * 2 + 1 + (lastRow && remainder ? columns - remainder : 0);
      item.node.style.gridColumn = `${start} / span 2`;
      item.node.style.gridRow = Math.floor(index / columns) + 1;
      fitBadge(item, (row.clientWidth - gap * (columns - 1)) / columns);
    });
    rows.push({position: row.dataset.position, columns});
  }
  await new Promise(resolve => requestAnimationFrame(resolve));
  const rect = node => node.getBoundingClientRect();
  const bounds = node => {
    const boxes = [rect(node), ...[...node.querySelectorAll('.laurel-branch')].map(rect)];
    const left = Math.min(...boxes.map(box => box.left)), top = Math.min(...boxes.map(box => box.top));
    const right = Math.max(...boxes.map(box => box.right)), bottom = Math.max(...boxes.map(box => box.bottom));
    return {left, top, right, bottom, width: right - left, height: bottom - top};
  };
  const intersects = (a, b) => a.left < b.right - 1 && a.right > b.left + 1 && a.top < b.bottom - 1 && a.bottom > b.top + 1;
  const elements = [...document.querySelectorAll('[data-kou-id]')];
  for (const node of elements) {
    const box = bounds(node);
    if (box.left < -.5 || box.top < -.5 || box.right > width + .5 || box.bottom > height + .5)
      errors.push(`${node.dataset.kouId}: extends outside the canvas`);
    if (node.classList.contains('main-image') && (box.width < 1 || box.height < 1))
      errors.push('image: no space remains for the main image');
  }
  for (let i = 0; i < elements.length; i++) {
    for (let j = i + 1; j < elements.length; j++) {
      if (intersects(bounds(elements[i]), bounds(elements[j])))
        errors.push(`${elements[i].dataset.kouId} overlaps ${elements[j].dataset.kouId}`);
    }
  }
  for (const item of badges) {
    const inner = rect(item.copy), outer = rect(item.node);
    if (inner.left < outer.left - .5 || inner.right > outer.right + .5 ||
        inner.top < outer.top - .5 || inner.bottom > outer.bottom + .5)
      errors.push(`${item.id}: text extends outside the badge`);
    for (const leaf of item.node.querySelectorAll('.laurel-branch')) {
      const box = rect(leaf);
      if (box.left < -.5 || box.right > width + .5 || box.top < -.5 || box.bottom > height + .5)
        errors.push(`${item.id}: branch extends outside the canvas`);
    }
  }
  if (errors.length) {
    const message = document.createElement('pre');
    message.className = 'layout-error';
    message.textContent = `Layout needs adjustment:\n${errors.join('\n')}`;
    document.body.append(message);
  }
  const geometry = node => {
    const box = rect(node);
    return {x: box.x, y: box.y, width: box.width, height: box.height};
  };
  return {errors, rows, badges: badges.map(item => ({id: item.id, ...geometry(item.node),
    text: geometry(item.copy), branches: [...item.node.querySelectorAll('.laurel-branch')].map(geometry)}))};
})().catch(error => {
  document.body.textContent = `Laurel layout failed: ${error.message}`;
  return {errors: [error.message], rows: [], badges: []};
});
