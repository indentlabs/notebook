// Document Editor JavaScript
// Medium Editor initialization, autosave, and metadata modal handling.
// For use with the Tailwind CSS-based document editor.

document.addEventListener('DOMContentLoaded', function() {
  // Only initialize if we're on the document edit page
  const editorElement = document.getElementById('editor');
  if (!editorElement) return;

  // Initialize Medium Editor
  window.editor = new MediumEditor('#editor', {
    targetBlank: true,
    autoLink: false,
    buttonLabels: 'fontawesome',
    placeholder: {
      text: 'Write as little or as much as you want!',
      hideOnClick: false
    },
    toolbar: {
      buttons: [
        'bold',
        'italic',
        'underline',
        'strikethrough',
        {
          name: 'h1',
          action: 'append-h2',
          aria: 'header type 1',
          tagNames: ['h2'],
          contentDefault: '<b>H1</b>',
          classList: ['custom-class-h1'],
          attrs: {'data-custom-attr': 'attr-value-h1'}
        },
        {
          name: 'h2',
          action: 'append-h3',
          aria: 'header type 2',
          tagNames: ['h3'],
          contentDefault: '<b>H2</b>',
          classList: ['custom-class-h2'],
          attrs: {'data-custom-attr': 'attr-value-h2'}
        },
        {
          name: 'h3',
          action: 'append-h4',
          aria: 'header type 3',
          tagNames: ['h4'],
          contentDefault: '<b>H3</b>',
          classList: ['custom-class-h3'],
          attrs: {'data-custom-attr': 'attr-value-h3'}
        },
        'justifyLeft',
        'justifyCenter',
        'justifyRight',
        'justifyFull',
        'orderedlist',
        'unorderedlist',
        'quote',
        'anchor',
        'removeFormat',
        'wordsmith'
      ]
    },
    extensions: {
      wordsmith: window.createWordsmithToolbarButton()
    },
    anchorPreview: {
      hideDelay: 0
    },
    paste: {
      forcePlainText: false
    }
  });

  // Strip background colors when copying to prevent dark mode backgrounds in clipboard
  editorElement.addEventListener('copy', function(e) {
    const selection = window.getSelection();
    if (!selection.rangeCount) return;

    // Get the selected HTML
    const range = selection.getRangeAt(0);
    const div = document.createElement('div');
    div.appendChild(range.cloneContents());

    // Remove background colors from all elements
    div.querySelectorAll('*').forEach(function(el) {
      el.style.removeProperty('background-color');
      el.style.removeProperty('background');
    });

    // Also clean inline style attributes that may contain background
    const html = div.innerHTML.replace(/background(-color)?:\s*[^;]+;?/gi, '');

    // Set the cleaned content on the clipboard
    e.clipboardData.setData('text/html', html);
    e.clipboardData.setData('text/plain', selection.toString());
    e.preventDefault();
  });

  // Medium Editor keeps its toolbar inside the window but doesn't know about
  // the sidebar toggle tabs (or the open sidebar beside them), so nudge the
  // toolbar left whenever it would run underneath them.
  window.editor.subscribe('positionedToolbar', function() {
    const toolbar = window.editor.getExtensionByName('toolbar').getToolbarElement();
    const tabEdges = Array.from(document.querySelectorAll('.js-sidebar-toggle-tab'))
      .map(tab => tab.getBoundingClientRect())
      .filter(rect => rect.width > 0)
      .map(rect => rect.left);
    if (!tabEdges.length) return;

    const margin = 8;
    const overflow = toolbar.getBoundingClientRect().right - (Math.min(...tabEdges) - margin);
    if (overflow > 0) {
      const left = parseFloat(toolbar.style.left) || 0;
      toolbar.style.left = Math.max(left - overflow, window.scrollX + margin) + 'px';
    }
  });

  // Add tooltips to toolbar buttons
  setTimeout(function() {
    const tooltips = {
      'bold': 'Bold (Ctrl+B)',
      'italic': 'Italic (Ctrl+I)',
      'underline': 'Underline (Ctrl+U)',
      'strikethrough': 'Strikethrough',
      'append-h2': 'Heading 1',
      'append-h3': 'Heading 2',
      'append-h4': 'Heading 3',
      'justifyLeft': 'Align Left',
      'justifyCenter': 'Align Center',
      'justifyRight': 'Align Right',
      'justifyFull': 'Justify',
      'insertorderedlist': 'Numbered List (type 1. and a space)',
      'insertunorderedlist': 'Bullet List (type * and a space)',
      'append-blockquote': 'Block Quote',
      'createLink': 'Insert Link (Ctrl+K)',
      'removeFormat': 'Clear Formatting',
      'wordsmith': 'Look up in Wordsmith'
    };

    document.querySelectorAll('.medium-editor-action').forEach(function(btn) {
      const action = btn.getAttribute('data-action');
      if (tooltips[action]) {
        btn.setAttribute('title', tooltips[action]);
      }
    });
  }, 100);

  // Set up CSRF token for AJAX requests
  $.ajaxSetup({
    headers: {
      'X-CSRF-Token': $('meta[name="csrf-token"]').attr('content')
    }
  });

  // Autosave timing
  const SAVE_DELAY_MS = 2000;                       // Save once typing pauses this long
  const MAX_SAVE_DELAY_MS = 30000;                  // ...or at most this long after the first unsaved change
  const RETRY_DELAYS_MS = [2000, 5000, 15000, 30000]; // Wait between retries after failed saves

  // Autosave variables
  let short_timer = null;           // Timer that resets on each change
  let long_timer = null;            // Timer that forces a save while someone keeps typing
  let retry_timer = null;           // Timer that retries a failed save
  let failed_attempts = 0;          // Failed saves in a row
  let save_in_flight = false;       // Only one save is sent at a time, so saves can't land out of order
  let save_requested = false;       // A save was asked for while one was in flight
  let has_unsaved_changes = false;  // Whether the server is missing any changes
  let autosave_hide_timeout = null; // Timeout for hiding success indicator

  // The title and body the server last confirmed, so unchanged documents aren't sent again
  let last_saved = {
    title: $('#document_title').val(),
    body: $('#editor').html()
  };

  const showSavedState = function() {
    $('.js-autosave-status').text('Saved');
    $('.js-autosave-icon').text('cloud_done').addClass('text-gray-400 dark:text-gray-500').removeClass('text-white text-red-400');
    $('#save-indicator').removeClass('bg-red-500 bg-opacity-90 pulse-animation').addClass('bg-gray-100 bg-opacity-80 dark:bg-gray-800 dark:bg-opacity-80');
    $('.js-autosave-status').removeClass('text-white').addClass('text-gray-500 dark:text-gray-400');

    // Update mini save indicator
    $('#mini-save-indicator i').removeClass('pulse-animation');
  };

  // Function to perform the actual save
  const performSave = function() {
    // Clear all timers; this save covers whatever they were waiting to send
    clearTimeout(short_timer);
    clearTimeout(long_timer);
    clearTimeout(retry_timer);
    short_timer = null;
    long_timer = null;
    retry_timer = null;

    // Send this save after the current one finishes, with whatever the editor holds then
    if (save_in_flight) {
      save_requested = true;
      return;
    }

    const title = $('#document_title').val();
    const body = $('#editor').html();

    if (title === last_saved.title && body === last_saved.body) {
      has_unsaved_changes = false;
      showSavedState();
      return;
    }

    console.log('Performing save');

    // Update save indicator to saving state (subtle)
    $('.js-autosave-status').text('Saving...');
    $('.js-autosave-icon').text('cloud_upload').addClass('text-gray-400').removeClass('text-gray-500 text-red-400');
    $('#save-indicator').removeClass('bg-red-500 bg-opacity-80').addClass('bg-gray-100 bg-opacity-80 dark:bg-gray-800 dark:bg-opacity-80 pulse-animation');
    $('.js-autosave-status').removeClass('text-white').addClass('text-gray-500 dark:text-gray-400');

    // Update mini save indicator
    $('#mini-save-indicator i').addClass('pulse-animation');

    // Do the autosave
    save_in_flight = true;
    const request = $.ajax({
      type: 'PATCH',
      url: $('#editor').data('save-url'),
      data: {
        document: {
          title: title,
          body: body,
          cached_word_count: countWords()
        }
      }
    });

    request.fail(function(jqXHR, textStatus) {
      // Update indicator to error state (subtle red)
      $('.js-autosave-status').text('Error!');
      $('.js-autosave-icon').text('cloud_off').addClass('text-white').removeClass('text-gray-400 text-gray-500');
      $('#save-indicator').removeClass('bg-gray-100 bg-opacity-80 dark:bg-gray-800 dark:bg-opacity-80 bg-green-100 bg-opacity-80 pulse-animation').addClass('bg-red-500 bg-opacity-90');
      $('.js-autosave-status').removeClass('text-gray-500 dark:text-gray-400').addClass('text-white');
      $('#mini-save-indicator i').removeClass('pulse-animation');

      // Try again, backing off so a struggling server isn't flooded with retries
      const retry_delay = RETRY_DELAYS_MS[Math.min(failed_attempts, RETRY_DELAYS_MS.length - 1)];
      failed_attempts++;
      retry_timer = setTimeout(performSave, retry_delay);
    });

    request.done(function() {
      failed_attempts = 0;
      last_saved = { title: title, body: body };

      // If more was typed while saving, the queued save will pick it up
      if ($('#document_title').val() !== title || $('#editor').html() !== body) {
        return;
      }

      has_unsaved_changes = false;
      showSavedState();

      // Brief subtle green flash for success
      $('#save-indicator').addClass('bg-green-100 bg-opacity-80 dark:bg-green-900 dark:bg-opacity-30');
      clearTimeout(autosave_hide_timeout);
      autosave_hide_timeout = setTimeout(function() {
        $('#save-indicator').removeClass('bg-green-100 bg-opacity-80 dark:bg-green-900 dark:bg-opacity-30');
      }, 800);
    });

    request.always(function() {
      save_in_flight = false;
      if (save_requested) {
        save_requested = false;
        performSave();
      }
    });
  };

  // Function to queue an autosave after a change
  const queueAutosave = function() {
    has_unsaved_changes = true;

    // Set long timer for the first unsaved change (won't be reset by further changes)
    if (!long_timer) {
      long_timer = setTimeout(function() {
        console.log('Long timer triggered - ' + MAX_SAVE_DELAY_MS + 'ms since first change');
        performSave();
      }, MAX_SAVE_DELAY_MS);
    }

    // Update indicator to show pending changes (subtle)
    $('.js-autosave-status').text('Unsaved');
    $('.js-autosave-icon').text('edit');

    // Clear and reset the short timer
    clearTimeout(short_timer);
    short_timer = setTimeout(function() {
      console.log('Short timer triggered - ' + SAVE_DELAY_MS + 'ms since last change');
      performSave();
    }, SAVE_DELAY_MS);
  };

  // Count words the same way the server does (word_count.js mirrors WordCountService). This reads
  // the HTML rather than textContent: textContent runs the last word of each paragraph into the
  // first word of the next, which undercounted by one word per paragraph.
  const countWords = function() {
    return NotebookWordCount.count(document.getElementById('editor').innerHTML);
  };

  // Function to count characters (uses textContent for efficiency)
  const countCharacters = function() {
    const text = document.getElementById('editor').textContent || '';
    return text.length;
  };

  // Function to calculate reading time (avg 200 words per minute)
  const calculateReadingTime = function(wordCount) {
    const minutes = Math.ceil(wordCount / 200);
    return minutes < 1 ? '<1' : minutes.toString();
  };

  // Update word count display
  const updateWordCount = function() {
    // Use optimized functions that read textContent directly
    const wordCount = countWords();
    const charCount = countCharacters();
    const readingTime = calculateReadingTime(wordCount);

    // Update navbar word count
    $('#word-count').text(wordCount);
    $('#mini-word-count').text(wordCount);

    // Update sidebar stats (use attribute selectors to update both desktop and mobile sidebars)
    $('[id="sidebar-word-count"]').text(wordCount.toLocaleString());
    $('[id="sidebar-char-count"]').text(charCount.toLocaleString());
    $('[id="sidebar-reading-time"]').text(readingTime);

    // Restore "fresh" state on word count circle - change back to teal gradient
    $('[id="word-count-circle"]')
      .removeClass('from-gray-400 to-gray-500')
      .addClass('from-teal-400 to-teal-600');
  };

  // Initial word count
  updateWordCount();

  // Debounced word count to prevent performance issues on large documents
  let wordCountTimeout = null;
  const debouncedWordCount = function() {
    clearTimeout(wordCountTimeout);
    wordCountTimeout = setTimeout(updateWordCount, 500); // Max 2x/sec instead of 60x/sec
  };

  // Trigger autosave and update word count on content changes
  window.editor.subscribe('editableInput', function() {
    // Queue an autosave
    queueAutosave();
    // Show "stale" state on word count circle - change to gray gradient
    $('[id="word-count-circle"]')
      .removeClass('from-teal-400 to-teal-600')
      .addClass('from-gray-400 to-gray-500');
    // Update word count (debounced for performance on large docs)
    debouncedWordCount();
  });

  // Trigger autosave on title changes
  $('#document_title').on('change', function() {
    queueAutosave();
  });

  // 'input' rather than 'keyup', so arrow keys and shortcuts don't queue saves
  $('#document_title').on('input', function() {
    if ($(this).val().length > 0) {
      queueAutosave();
    }
  });

  // Prevent Enter from submitting the form, focus editor instead
  $('#document_title').on('keydown', function(e) {
    if (e.key === 'Enter') {
      e.preventDefault();
      $('#editor').focus();
    }
  });

  // Manual save on click - immediate save, not queued
  $('.js-autosave-status').on('click', performSave);

  // Set up beforeunload handler to warn about unsaved changes
  window.addEventListener('beforeunload', function(e) {
    // Only show warning if we have unsaved changes
    if (has_unsaved_changes) {
      // Modern browsers
      e.preventDefault();
      e.returnValue = ''; // Chrome requires this

      // Legacy browsers (return value is ignored in modern browsers)
      return 'You have unsaved changes. Are you sure you want to leave?';
    }
  });

  // Alternative legacy approach for older browsers
  window.onbeforeunload = function() {
    if (has_unsaved_changes) {
      return 'You have unsaved changes. Are you sure you want to leave?';
    }
  };

  // Allow entering `tab` into the editor
  $(document).delegate('#editor', 'keydown', function(e) {
    const keyCode = e.keyCode || e.which;
    if (keyCode === 9) {
      e.preventDefault();
    }
  });

  // Keyboard shortcuts
  $(document).on('keydown', function(e) {
    // Save (Ctrl+S)
    if (e.ctrlKey && e.key === 's') {
      e.preventDefault();
      performSave();
    }
  });

  // Handle Save & Close button click for all metadata modals
  $('.save-metadata-button').on('click', function() {
    // Get the form closest to this button
    const form = $(this).closest('form.metadata-form');

    // Show saving state
    const button = $(this);
    const originalText = button.text();
    button.html('<i class="material-icons text-sm align-middle mr-1">hourglass_top</i> Saving...');
    button.prop('disabled', true);

    // Submit the form via AJAX
    $.ajax({
      type: 'PATCH',
      url: form.attr('action'),
      data: form.serialize(),
      success: function() {
        // Show success state
        button.html('<i class="material-icons text-sm align-middle mr-1">check</i> Saved!');

        // Close the modal after a short delay
        setTimeout(function() {
          // Reset button
          button.html(originalText);
          button.prop('disabled', false);

          // The modal should already be closed by the @click="open = false" on the button
        }, 1000);
      },
      error: function() {
        // Show error state
        button.html('<i class="material-icons text-sm align-middle mr-1">error</i> Error!');

        // Reset button after delay
        setTimeout(function() {
          button.html(originalText);
          button.prop('disabled', false);
        }, 2000);
      }
    });
  });
});
