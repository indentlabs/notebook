(function () {
  function setupConstellation() {
    const root = document.querySelector('[data-constellation]');
    if (!root || root.dataset.ready) return;
    root.dataset.ready = 'true';
    const graph = JSON.parse(root.dataset.constellation);
    const world = root.querySelector('[data-world]');
    const hub = root.classList.contains('hub-map');
    const picker = root.querySelector('[data-star]');
    const detail = root.querySelector('.star-detail');
    const key = root.querySelector('.star-key');
    const sky = d3.select(root.querySelector('svg'));
    const dialog = root.querySelector('.star-explorer');
    const search = dialog.querySelector('input');
    const results = dialog.querySelector('.star-results');
    const typeButtons = [...dialog.querySelectorAll('[data-type]')];
    const filters = new Set();
    let available = [];
    let motion;
    const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
    const camera = d3.zoom().scaleExtent([0.75, 5])
      .filter(() => (dialog.open || d3.event.type !== 'wheel') && !d3.event.button && (dialog.open || !d3.event.touches || d3.event.touches.length > 1))
      .on('zoom', () => sky.select('.sky-layer').attr('transform', d3.event.transform));
    sky.call(camera).on('dblclick.zoom', null);
    let width, height, nodes, links, stars, labels, chosen, limited;

    function element(parent, tag, text) {
      const el = document.createElement(tag);
      el.textContent = text;
      parent.appendChild(el);
      return el;
    }

    function focusPage(node) {
      if (limited) {
        chosen = node;
        draw();
      } else {
        choose(node, true);
      }
    }

    // Preview the neighborhood without changing the picker or detail panel.
    let previewStar;
    function highlight(preview = null) {
      previewStar = preview;
      const node = preview || chosen;
      const near = other => node === other || node.neighbors.has(other);
      stars.attr('opacity', d => near(d) ? 1 : preview ? 0.27 : 0.78);
      stars.select('.halo').attr('opacity', d => node === d ? 0.5 : near(d) ? 0.29 : 0.12);
      stars.select('.focus-ring').attr('visibility', d => node === d ? 'visible' : 'hidden');
      const connected = d => d.source === node || d.target === node;
      links.attr('stroke', d => connected(d) ? '#fae4a8' : '#8ca9e5')
        .attr('stroke-width', d => connected(d) ? (preview ? 2.2 : 1.7) : 0.9)
        .attr('opacity', d => connected(d) ? 0.95 : preview ? 0.09 : 0.42);

      placeLabels(node);
    }

    function choose(node, center) {
      chosen = node;
      picker.value = node.key;
      highlight();

      detail.replaceChildren();
      detail.style.setProperty('--c', node.color);
      detail.style.setProperty('--wash', node.color + '14');
      element(detail, 'a', node.name + ' ↗').href = node.url;
      element(detail, 'small', node.type + ' · ' + node.world + ' · ' + node.neighbors.size +
        (node.neighbors.size === 1 ? ' connection' : ' connections'));
      if (filters.size && !node.neighbors.size) {
        element(detail, 'small', 'No connections among the selected page types.');
      } else if (hub && !node.neighbors.size) {
        element(detail, 'small', 'No visible links yet. Page mentions and linked fields draw connections here.');
      }
      const neighbors = [...node.neighbors];
      const addNeighbor = other => {
        const button = element(detail, 'button', other.name);
        button.type = 'button';
        button.className = 'pill';
        button.style.setProperty('--c', other.color);
        button.onclick = () => focusPage(other);
      };
      const preview = hub && !dialog.open ? 3 : neighbors.length;
      neighbors.slice(0, preview).forEach(addNeighbor);
      if (neighbors.length > preview) {
        const more = element(detail, 'button', '+' + (neighbors.length - preview) + ' more');
        more.type = 'button';
        more.onclick = () => {
          more.remove();
          neighbors.slice(preview).forEach(addNeighbor);
        };
      }
      if (center) {
        const k = d3.zoomTransform(sky.node()).k;
        sky.call(camera.transform, k === 1 ? d3.zoomIdentity :
          d3.zoomIdentity.translate(width / 2, height / 2).scale(k).translate(-node.x, -node.y));
      }
    }

    function placeLabels(node) {
      // Keep labels inside the frame and reserve space for the selected page first.
      labels.selectAll('*').remove();
      const occupied = [];
      [node, ...nodes.filter(d => node.neighbors.has(d)), ...(previewStar ? [] : nodes.slice(0, 8))].filter((d, i, all) => all.indexOf(d) === i).forEach(d => {
        const shortName = d.name.split(' · ')[0];
        const name = shortName.length > 21 ? shortName.slice(0, 20) + '…' : shortName;
        const size = d === node ? 14 : 11;
        const half = Math.min(width / 2 - 8, name.length * size * 0.29 + 6);
        const x = Math.max(half + 4, Math.min(width - half - 4, d.x));
        const y = d.y + d.r + 16;
        if (y > height - 6 || occupied.some(p => Math.abs(p.y - y) < 18 && Math.abs(p.x - x) < p.half + half)) return;
        if (d !== node && nodes.some(n => n !== d && Math.abs(n.x - x) < half + n.r && Math.abs(n.y - y + 4) < n.r + 5)) return;
        occupied.push({ x, y, half });
        labels.append('text').datum({ star: d, half }).attr('x', x).attr('y', y).attr('text-anchor', 'middle')
          .attr('fill', d === node ? '#fff0bc' : '#e1ebff').attr('font-size', size).attr('font-weight', 650)
          .attr('stroke', '#101932').attr('stroke-width', 4).attr('paint-order', 'stroke').text(name);
      });
    }

    function paintPositions() {
      stars.attr('transform', d => 'translate(' + d.x + ',' + d.y + ')');
      links.attr('x1', d => d.source.x).attr('x2', d => d.target.x)
        .attr('y1', d => d.source.y).attr('y2', d => d.target.y);
      labels.selectAll('text')
        .attr('x', d => Math.max(d.half + 4, Math.min(width - d.half - 4, d.star.x)))
        .attr('y', d => d.star.y + d.star.r + 16);
    }

    // Apply only the change in each orbit so dragging can move its center.
    // The spring simulation owns positions while dragging and settling.
    let visible = false, idle = false, frame, lastTick, elapsed = 0;
    function drift(now) {
      if (!sky.node().isConnected || reducedMotion.matches || !visible || !motion) {
        stopDrift();
        return;
      }
      frame = requestAnimationFrame(drift);
      const delta = now - lastTick;
      if (delta < 50) return;
      lastTick = now;
      elapsed += Math.min(delta, 100) / 1000;
      const scale = Math.min(1, elapsed / 3) / Math.max(1, d3.zoomTransform(sky.node()).k);
      nodes.forEach((d, i) => {
        const phase = i * 2.4;
        const x = 3 * scale * Math.sin(phase + elapsed * (0.31 + i % 7 * 0.025));
        const y = 2 * scale * Math.cos(phase + elapsed * (0.28 + i % 5 * 0.03));
        d.x += x - d.offsetX;
        d.y += y - d.offsetY;
        d.homeX += x - d.offsetX;
        d.homeY += y - d.offsetY;
        d.offsetX = x;
        d.offsetY = y;
      });
      paintPositions();
    }

    function stopDrift() {
      cancelAnimationFrame(frame);
      frame = null;
    }

    function startDrift() {
      if (!visible || !motion || !idle || frame || reducedMotion.matches) return;
      lastTick = performance.now();
      frame = requestAnimationFrame(drift);
    }

    new IntersectionObserver(([entry]) => {
      visible = entry.isIntersecting;
      if (visible) {
        reducedMotion.addEventListener('change', startDrift);
        startDrift();
      } else {
        reducedMotion.removeEventListener('change', startDrift);
        stopDrift();
      }
    }).observe(sky.node());

    function enableDragging(layer) {
      // Spring back to the fitted layout, with a small tug from the held star.
      nodes.forEach(d => {
        d.offsetX = d.offsetY = 0;
        d.homeX = d.x;
        d.homeY = d.y;
        d.vx = d.vy = 0;
      });
      let held;
      const springs = d3.forceSimulation(nodes).stop().velocityDecay(0.32).alphaDecay(0.1)
        .force('tether', () => {
          nodes.forEach(d => {
            const pull = held && held.neighbors.has(d) ?
              Math.min(0.22, 42 / Math.max(1, Math.hypot(held.x - held.homeX, held.y - held.homeY))) : 0;
            const dx = pull ? pull * (held.x - held.homeX) : 0;
            const dy = pull ? pull * (held.y - held.homeY) : 0;
            d.vx += (d.homeX + dx - d.x) * 0.13;
            d.vy += (d.homeY + dy - d.y) * 0.13;
          });
        })
        .force('collision', d3.forceCollide(d => d.r + 2).strength(0.7))
        .on('tick', paintPositions)
        .on('end', () => {
          placeLabels(previewStar || chosen);
          idle = true;
          startDrift();
        });
      motion = springs;
      elapsed = 0;
      idle = true;
      startDrift();

      // Use layer coordinates so the grab point stays under the pointer at any zoom.
      stars.on('pointerenter', d => {
        if (!held && !d3.event.buttons && d3.event.pointerType !== 'touch') highlight(d);
      }).on('pointerleave', d => {
        if (previewStar === d) highlight();
      });
      stars.call(d3.drag().container(() => layer.node()).clickDistance(4)
        .on('start', function (d) {
          const start = d3.event;
          const star = d3.select(this);
          start.on('drag', () => {
            if (motion !== springs || (held && held !== d)) return;
            const { x, y } = d3.event;
            if (!held) {
              if (Math.hypot(x - start.x, y - start.y) * d3.zoomTransform(sky.node()).k < 4) return;
              held = d;
              star.raise().classed('is-held', true);
              choose(d, false);
              if (!reducedMotion.matches) {
                idle = false;
                stopDrift();
                springs.alpha(1).alphaTarget(0.3).restart();
              }
            }
            const pad = d.r + 7;
            d.x = d.fx = Math.max(pad, Math.min(width - pad, x));
            d.y = d.fy = Math.max(pad, Math.min(height - pad - 18, y));
            paintPositions();
          }).on('end', () => {
            if (motion !== springs || held !== d) return;
            held = null;
            star.classed('is-held', false);
            d.homeX = d.x;
            d.homeY = d.y;
            d.fx = d.fy = null;
            springs.alphaTarget(0);
            placeLabels(previewStar || chosen);
          });
        }));
    }

    function draw() {
      stopDrift();
      if (motion) motion.stop();
      motion = null;
      previewStar = null;
      width = sky.node().clientWidth;
      height = sky.node().clientHeight;
      if (!width || !height) return;
      sky.selectAll('*').remove();
      sky.call(camera.transform, d3.zoomIdentity);
      const byId = new Map();
      graph.nodes.forEach(d => {
        if (filters.size && !filters.has(d.type)) return;
        if (!world || world.value === 'all' || String(d.world_id) === world.value) byId.set(d.key, { ...d, neighbors: new Set() });
      });
      let edges = [];
      graph.edges.forEach(([a,b]) => {
        const source = byId.get(a), target = byId.get(b);
        if (!source || !target) return;
        source.neighbors.add(target);
        target.neighbors.add(source);
        edges.push({source, target});
      });
      nodes = Array.from(byId.values()).filter(d => hub || dialog.open || d.neighbors.size).sort((a,b) => b.neighbors.size - a.neighbors.size);
      available = nodes.slice().sort((a,b) => a.name.localeCompare(b.name));
      updateResults();
      // Bound layout work on large notebooks. Keep the busiest pages in this world.
      limited = nodes.length > 180;
      if (limited) {
        const focus = chosen && byId.get(chosen.key);
        const priority = focus ? [focus, ...focus.neighbors, ...nodes] : nodes;
        const keep = new Set([...new Set(priority)].slice(0, 180));
        edges = edges.filter(e => keep.has(e.source) && keep.has(e.target));
        nodes = [...keep];
      }
      key.replaceChildren();
      picker.replaceChildren();
      const counter = root.querySelector('.star-count');
      counter.textContent = (limited ? 'Highlights · ' : '') + nodes.length + (nodes.length === 1 ? ' page  ·  ' : ' pages  ·  ') + edges.length + (edges.length === 1 ? ' connection' : ' connections');
      if (!nodes.length) {
        chosen = null;
        if (dialog.open) {
          detail.textContent = 'No pages match these filters. Try another page type or reset filters.';
          return;
        }
        detail.textContent = 'These pages link to other worlds. Choose All worlds to see their connections.';
        return;
      }
      available.forEach(d => picker.add(new Option(d.name, d.key)));
      const colors = new Map(nodes.map(d => [d.type,d.color]));
      colors.forEach((color, type) => {
        const span = element(key, 'span', '');
        element(span, 'i', '').style.background = color;
        span.append(type);
      });

      // Lay out the network before painting so it stays still while reading.
      const groups = Array.from(new Set(nodes.map(d => d.world_id)));
      const unit = Math.min(1.25, Math.sqrt(width * height / nodes.length) / 66);
      nodes.forEach(d => {
        d.r = Math.max(4, unit * (d.image ? 13 : 3 + Math.sqrt(d.neighbors.size) * 2.3));
        d.anchor = (groups.indexOf(d.world_id) + 0.5) / groups.length;
      });
      const horizontal = width > height;
      const simulation = d3.forceSimulation(nodes).stop()
        .force('links', d3.forceLink(edges).distance(48 * unit).strength(0.36))
        .force('charge', d3.forceManyBody().strength(-135 * unit).distanceMax(180))
        .force('x', d3.forceX(d => width * (horizontal ? d.anchor : 0.5)).strength(0.075))
        .force('y', d3.forceY(d => height * (horizontal ? 0.5 : d.anchor)).strength(0.075))
        .force('collision', d3.forceCollide(d => d.r + 5));
      simulation.tick(160);
      const fit = (axis, low, high) => {
        const extent = d3.extent(nodes, d => d[axis]);
        const scale = d3.scaleLinear().domain(extent).range([low, high]);
        nodes.forEach(d => { d[axis] = scale(d[axis]); });
      };
      fit('x', 35, width - 35);
      fit('y', 82, height - 84);
      if ((hub || dialog.open) && nodes.length <= 9) {
        const radius = Math.min(width * 0.33, height * 0.31);
        nodes.forEach((d, i) => {
          const angle = i * Math.PI * 2 / nodes.length - Math.PI / 4;
          d.x = width / 2 + (nodes.length === 1 ? 0 : radius * Math.cos(angle));
          d.y = height / 2 + (nodes.length === 1 ? 0 : radius * Math.sin(angle));
          d.r = nodes.length === 1 ? 34 : Math.min(23, radius * 1.8 / nodes.length);
        });
      }
      const layer = sky.append('g').attr('class','sky-layer');
      for (let i = 1; i <= 240; i++) {
        layer.append('circle').classed('twinkle', i % 13 === 0)
          .attr('cx', width * ((i * 0.61803) % 1)).attr('cy', height * ((i * i * 0.317) % 1))
          .attr('r', i % 13 === 0 ? 1.4 : 0.65).attr('fill', '#bed5ff').attr('opacity', i % 5 * 0.12 + 0.12);
      }
      if (hub) {
        const dial = layer.append('g').attr('transform', 'translate(' + width / 2 + ',' + height / 2 + ')');
        const radius = Math.min(width, height) * 0.4;
        [0.52, 0.94, 1].forEach((scale, i) => {
          dial.append('circle').attr('r', radius * scale).attr('fill', 'none')
            .attr('stroke', '#a8bbfa').attr('opacity', 0.22).attr('stroke-dasharray', i === 1 ? '1 5' : 'none');
        });
        for (let i = 0; i < 60; i++) {
          dial.append('line').attr('transform', 'rotate(' + i * 6 + ')').attr('y1', radius)
            .attr('y2', radius + (i % 5 ? 3 : 9)).attr('stroke', '#ced9ff').attr('opacity', 0.45);
        }
      }
      if (groups.length === 2 && horizontal) {
        groups.forEach((id, index) => {
          const name = nodes.find(d => d.world_id === id).world;
          layer.append('text').attr('x', width * (index ? 0.75 : 0.25)).attr('y', 51)
            .attr('text-anchor', 'middle').attr('fill', '#bccffb').attr('letter-spacing', 2)
            .attr('font-size', 11).attr('font-weight', 700).text(name.slice(0, 22).toUpperCase());
        });
      }
      links = layer.append('g').selectAll('line').data(edges).join('line')
        .attr('pointer-events', 'none');
      stars = layer.append('g').selectAll('g').data(nodes).join('g')
        .attr('class', 'page-star')
        .on('click', d => limited ? focusPage(d) : choose(d, false));
      stars.append('title').text(d => d.name + ' · ' + d.type + ' · Drag to move');
      stars.append('circle').attr('class','halo').attr('r',d => d.r + 6).attr('fill', d => d.color);
      stars.append('circle').attr('r',d => d.r).attr('fill',d => d.color).attr('stroke','#f6f9ff').attr('stroke-width',1);
      layer.append('defs').append('clipPath').attr('id', 'star-image-clip')
        .attr('clipPathUnits', 'objectBoundingBox').append('circle').attr('cx', 0.5).attr('cy', 0.5).attr('r', 0.5);
      stars.filter(d => d.image).append('image').attr('href',d => d.image)
        .attr('x', d => 2-d.r).attr('y', d => 2-d.r).attr('width',d => 2*d.r-4).attr('height',d => 2*d.r-4)
        .attr('preserveAspectRatio','xMidYMid slice').attr('clip-path','url(#star-image-clip)');
      if ((hub || dialog.open) && nodes.length <= 9) {
        stars.filter(d => !d.image).append('text').text(d => d.name.charAt(0).toUpperCase())
          .attr('font-size', d => d.r).attr('fill', '#101932').attr('font-weight', 800)
          .attr('dy', '0.35em').attr('text-anchor', 'middle');
      }
      stars.append('circle').attr('class','focus-ring').attr('r',d => d.r + 4).attr('stroke','#ffe29a')
        .attr('stroke-width',2).attr('fill','none');
      labels = layer.append('g').attr('pointer-events','none');
      paintPositions();
      enableDragging(layer);
      choose(nodes.find(d => chosen && d.key === chosen.key) || nodes[0], false);
    }

    // Search selects a star without removing its neighbors from the map.
    function updateResults() {
      const text = search.value.trim().toLocaleLowerCase();
      results.replaceChildren();
      results.hidden = !dialog.open || !text;
      if (results.hidden) return;
      const matches = available.filter(node => node.name.toLocaleLowerCase().includes(text));
      if (!matches.length) element(results, 'small', 'No matching pages in this view.');
      matches.slice(0, 30).forEach(node => {
        const button = element(results, 'button', node.name);
        button.type = 'button';
        button.style.setProperty('--c', node.color);
        element(button, 'small', node.type + ' · ' + node.world);
        button.onclick = () => {
          search.value = '';
          updateResults();
          focusPage(node);
          detail.querySelector('a').focus({ preventScroll: true });
          detail.scrollIntoView({ block: 'nearest' });
        };
      });
      if (matches.length > 30) element(results, 'small', 'Showing 30 of ' + matches.length + '. Keep typing to narrow the list.');
    }

    search.oninput = updateResults;
    search.onkeydown = event => {
      if (event.key === 'Enter') {
        event.preventDefault();
        results.querySelector('button')?.click();
      }
    };

    function applyFilters() {
      typeButtons.forEach(button => {
        button.setAttribute('aria-pressed', String(filters.has(button.dataset.type)));
      });
      draw();
    }
    typeButtons.forEach(button => {
      button.onclick = () => {
        const type = button.dataset.type;
        if (filters.has(type)) filters.delete(type);
        else filters.add(type);
        applyFilters();
      };
    });
    dialog.querySelector('[data-clear]').onclick = () => {
      filters.clear();
      search.value = '';
      if (world) world.value = 'all';
      applyFilters();
    };

    // Move the live chart into the modal top layer, keeping a placeholder
    // for each control so the surrounding page retains its scroll position.
    const homes = new Map();
    function move(el, target) {
      const slot = document.createElement('div');
      slot.style.height = el.offsetHeight + 'px';
      el.replaceWith(slot);
      homes.set(el, slot);
      target.prepend(el);
    }
    const expand = root.querySelector('[data-expand]');
    expand.onclick = () => {
      move(sky.node().parentElement, dialog.querySelector('.explorer-stage'));
      move(detail, dialog.querySelector('.explorer-selection'));
      if (world) move(world, dialog.querySelector('.explorer-options'));
      dialog.showModal();
      draw();
    };
    dialog.querySelector('[data-close]').onclick = () => dialog.close();
    dialog.onclose = () => {
      homes.forEach((slot, el) => slot.replaceWith(el));
      homes.clear();
      filters.clear();
      search.value = '';
      applyFilters();
      expand.focus({ preventScroll: true });
    };

    if (world) world.onchange = () => { chosen = null; draw(); };
    picker.onchange = () => {
      const target = nodes.find(d => d.key === picker.value);
      if (target) focusPage(target);
      else {
        chosen = { key: picker.value };
        draw();
      }
    };
    root.querySelectorAll('[data-camera]').forEach(button => {
      button.onclick = () => {
        if (button.dataset.camera === 'reset') draw();
        else if (chosen) {
          const factor = button.dataset.camera === 'plus' ? 1.45 : 1 / 1.45;
          const k = Math.min(5, Math.max(1, d3.zoomTransform(sky.node()).k * factor));
          sky.call(camera.transform, k === 1 ? d3.zoomIdentity :
            d3.zoomIdentity.translate(width / 2, height / 2).scale(k).translate(-chosen.x, -chosen.y));
        }
      };
    });
    new ResizeObserver(() => {
      if (width !== sky.node().clientWidth || height !== sky.node().clientHeight) draw();
    }).observe(sky.node());
    draw();
  }

  document.addEventListener('DOMContentLoaded', setupConstellation);
  document.addEventListener('turbolinks:load', setupConstellation);
  setupConstellation();
})();
