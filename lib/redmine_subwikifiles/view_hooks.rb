module RedmineSubwikifiles
  # Responsible for injecting JavaScript and CSS into Redmine views (layouts/base).
  # Handles the interactive "Fix" buttons for orphan files and displays file paths in the editor.
  class ViewHooks < Redmine::Hook::ViewListener
    Rails.logger.info "RedmineSubwikifiles: ViewHooks file loaded"
    
    def initialize
      super
      Rails.logger.info "RedmineSubwikifiles: ViewHooks initialized"
    end
    
    # Inject JS to handle "fix file" buttons and show file path in edit mode
    def view_layouts_base_html_head(context = {})
      Rails.logger.info "RedmineSubwikifiles: view_layouts_base_html_head called"
      
      controller = context[:controller]
      return '' unless controller
      
      # 1. Existing JS for 'fix file' buttons (orphans)
      js = build_js(controller)
      response = javascript_tag(js)
      
      # 2. JS for folder buttons
      folder_js = build_folder_js(controller)
      response += javascript_tag(folder_js) if folder_js.present?
      
      # 3. CSS for folder notice
      folder_css = build_folder_css(controller)
      response += content_tag(:style, folder_css.html_safe) if folder_css.present?
      
      # 3. Inject file path info if in Wiki Edit mode
      if controller.is_a?(WikiController) && controller.action_name == 'edit'
        file_path = controller.instance_variable_get(:@associated_file_path)
        if file_path
           # Calculate relative path from base
           base_dir = RedmineSubwikifiles.base_path
           relative_path = file_path.sub(base_dir, '')
           
           # Ensure it starts with /
           relative_path = "/#{relative_path}" unless relative_path.start_with?('/')
           
           safe_path = CGI.escapeHTML(relative_path)
           
           # Use simple <p> tag to match other form fields
           info_html = <<~HTML.strip.gsub("\n", "")
             <p id="subwikifiles_path_info">
               #{safe_path}
             </p>
           HTML
           
           path_js = <<~JS
             $(document).ready(function() {
               var infoHtml = '#{escape_javascript(info_html)}';
               var $info = $(infoHtml);
               
               var movePathInfo = function() {
                 if ($('#subwikifiles_path_info').length > 0) return; // Already present
                 
                 // Try to insert after comments field
                 // Selectors: #wiki_page_comments (standard), #content_comments (observed)
                 var commentField = $('#wiki_page_comments, #content_comments').first();
                 var target = commentField.closest('p');
                 
                 if (target.length) {
                   target.after($info);
                   console.log('RedmineSubwikifiles: Injected path info after comments');
                 } else {
                   // Fallback: prepend to attachments fields
                   // Selectors: #attachments_fields (standard), #new-attachments (observed)
                   var attachments = $('#attachments_fields, #new-attachments').first();
                   if (attachments.length) {
                      attachments.before($info);
                      console.log('RedmineSubwikifiles: Injected path info before attachments');
                   } else {
                      // Final fallback: append to form
                      var form = $('#wiki_form');
                      if (form.length) {
                        form.append($info);
                        console.log('RedmineSubwikifiles: Injected path info at end of form');
                      }
                   }
                 }
               };
               
               setTimeout(movePathInfo, 100);
             });
           JS
           
           response += javascript_tag(path_js)
        end
      end
      
      response
    end

    private

    def build_js(controller)
      return '' unless controller
      return '' unless controller.class.name == 'WikiController'
      return '' unless ['index', 'show', 'edit'].include?(controller.action_name)
      
      pending_files_json = controller.instance_variable_get(:@pending_files_json)
      return '' unless pending_files_json.present?
      
      translations = {
        fix_wiki: I18n.t('redmine_subwikifiles.tooltips.fix_wiki'),
        fix_attachment: I18n.t('redmine_subwikifiles.tooltips.fix_attachment'),
        confirm_wiki: I18n.t('redmine_subwikifiles.confirmations.fix_wiki'),
        confirm_attachment: I18n.t('redmine_subwikifiles.confirmations.fix_attachment'),
        parent_info: I18n.t('redmine_subwikifiles.confirmations.parent_info'),
        fix_failed: I18n.t('redmine_subwikifiles.errors.fix_failed')
      }
      
      js_code = <<~JS
          (function() {
            var filesData = #{pending_files_json};
            var i18n = #{translations.to_json};
            
            // Inject CSS for the button (same design as folder-action-btn)
            var style = document.createElement('style');
            style.innerHTML = `
              .fix-file-btn {
                color: #fff !important;
                text-decoration: none !important;
                margin: 0 2px;
                font-size: 0.9em;
                cursor: pointer;
                padding: 0px 7px;
                border: none;
                border-radius: 3px;
                display: inline-block;
                transition: background-color 0.2s;
                background-color: #28a745;
              }
              .fix-file-btn:hover {
                background-color: #218838;
                text-decoration: none !important;
                color: #fff !important;
              }
            `;
            document.head.appendChild(style);
            
            function createFixButton(filename, type) {
              var btn = document.createElement('a');
              btn.href = 'javascript:void(0)'; // Prevent navigation
              btn.className = 'fix-file-btn';
              
              // Tooltip
              var tooltip = type === 'wiki' ? i18n.fix_wiki : i18n.fix_attachment;
              btn.title = tooltip;
              
              btn.addEventListener('click', function(e) {
                e.preventDefault();
                e.stopPropagation(); // Stop bubbling just in case
                console.log('Fix button clicked', filename, type);
                // alert('Debug: Button clicked for ' + filename); 
                
                if (btn.getAttribute('data-working')) return;
                
                var pathParts = location.pathname.split('/');
                var projectIndex = pathParts.indexOf('projects');
                var projectId = projectIndex >= 0 ? pathParts[projectIndex + 1] : null;
                
                var pageId = null;
                var wikiIndex = pathParts.indexOf('wiki');
                if (wikiIndex >= 0 && pathParts.length > wikiIndex + 1) {
                  pageId = pathParts[wikiIndex + 1];
                }
                
                var confirmMsg;
                if (type === 'wiki') {
                  confirmMsg = i18n.confirm_wiki.replace('%{file}', filename);
                  if (pageId) {
                     confirmMsg += "\\n" + i18n.parent_info.replace('%{parent}', decodeURIComponent(pageId));
                  }
                } else {
                  confirmMsg = i18n.confirm_attachment.replace('%{file}', filename);
                }
                
                if (!confirm(confirmMsg)) return;
                
                // Check if we're in edit mode
                var textarea = document.querySelector('textarea#content_text');
                var isEditMode = textarea && textarea.offsetParent !== null; // offsetParent check ensures it's visible
                var cursorPosition = isEditMode ? textarea.selectionStart : null;
                
                btn.setAttribute('data-working', 'true');
                btn.style.opacity = '0.5';
                btn.innerHTML = ' ...';
                
                if (type === 'attachment' && !pageId) {
                  if (wikiIndex >= 0 && pathParts.length > wikiIndex + 1) {
                     pageId = pathParts[wikiIndex + 1];
                  }
                }

                var url = type === 'wiki' ? 
                  '/projects/' + projectId + '/subwikifiles/fix_frontmatter' :
                  '/projects/' + projectId + '/subwikifiles/attach_file';
                  
                var body = type === 'wiki' ? 
                  JSON.stringify({ files: [filename], page_id: pageId }) :
                  JSON.stringify({ file: filename, page_id: pageId });
                
                var tokenMeta = document.querySelector('meta[name="csrf-token"]');
                var csrfToken = tokenMeta ? tokenMeta.content : null;

                console.log('RedmineSubwikifiles: Sending request to ' + url, body);
                fetch(url, {
                  method: 'POST',
                  headers: {
                    'Content-Type': 'application/json',
                    'X-CSRF-Token': csrfToken
                  },
                  body: body
                })
                .then(function(r) { 
                  console.log('RedmineSubwikifiles: Received response status ' + r.status);
                  if (!r.ok) {
                    return r.text().then(function(text) {
                      try {
                        var json = JSON.parse(text);
                        throw new Error(json.error || 'Server error ' + r.status);
                      } catch(e) {
                        if (e.message.includes('Server error')) throw e;
                        throw new Error('Server error ' + r.status + ': ' + text.substring(0, 100));
                      }
                    });
                  }
                  return r.json(); 
                })
                .then(function(data) {
                  console.log('RedmineSubwikifiles: Response data', data);
                  if ((data.fixed && data.fixed.length > 0) || data.success) {
                    // If in edit mode, insert link at cursor
                    if (isEditMode) {
                      var link = '';
                      
                      if (type === 'wiki') {
                        // Wiki page link
                        link = '[[' + filename + ']]';
                      } else {
                        // Attachment link - check if it's an image
                        var imageExtensions = ['png', 'jpg', 'jpeg', 'gif', 'svg', 'bmp'];
                        var ext = filename.split('.').pop().toLowerCase();
                        
                        if (imageExtensions.indexOf(ext) >= 0) {
                          // Inline image (Markdown syntax)
                          link = '![](' + filename + ')';
                        } else {
                          // Regular attachment link
                          link = '[' + filename + '](attachment:' + filename + ')';
                        }
                      }
                      
                      var textBefore = textarea.value.substring(0, cursorPosition);
                      var textAfter = textarea.value.substring(cursorPosition);
                      textarea.value = textBefore + link + textAfter;
                      
                      // Move cursor after the inserted link
                      textarea.selectionStart = textarea.selectionEnd = cursorPosition + link.length;
                      textarea.focus();
                      textarea.dispatchEvent(new Event('input', { bubbles: true }));
                      
                      // Robust removal logic
                      var entry = btn.closest('.orphan-file-entry');
                      var flashWarning = btn.closest('.flash.warning');
                      
                      if (entry) {
                        // 1. Clean up adjacent commas and spaces
                        var parent = entry.parentNode;
                        var nodes = Array.from(parent.childNodes);
                        var index = nodes.indexOf(entry);
                        
                        // Check following node for comma
                        if (index < nodes.length - 1) {
                          var next = nodes[index + 1];
                          if (next.nodeType === 3 && /^\s*,/.test(next.nodeValue)) {
                            next.nodeValue = next.nodeValue.replace(/^\s*,\s*/, ' ');
                          }
                        } 
                        // If no next comma, check previous node for comma (if it was the last item)
                        else if (index > 0) {
                          var prev = nodes[index - 1];
                          if (prev.nodeType === 3 && /,\s*$/.test(prev.nodeValue)) {
                            prev.nodeValue = prev.nodeValue.replace(/\s*,\s*$/, ' ');
                          }
                        }
                        
                        // 2. Decrement the count in the flash message text
                        if (flashWarning) {
                          var walker = document.createTreeWalker(flashWarning, NodeFilter.SHOW_TEXT, null, false);
                          var textNode;
                          while (textNode = walker.nextNode()) {
                            // Look for "X files" or "X Dateien"
                            var match = textNode.nodeValue.match(/(\\d+)\s+(files|Datei(en)?)/i);
                            if (match) {
                              var count = parseInt(match[1]);
                              if (count > 0) {
                                textNode.nodeValue = textNode.nodeValue.replace(match[0], (count - 1) + ' ' + match[2]);
                              }
                              break;
                            }
                          }
                        }

                        // 3. Remove the entry span (contains filename, error, and button)
                        entry.remove();
                        
                        // 4. Check if flash should be removed (no more orphan entries)
                        if (flashWarning && !flashWarning.querySelector('.orphan-file-entry')) {
                          flashWarning.remove();
                        }
                      }
                    } else {
                      // View mode: remove entry without reload
                      var entry = btn.closest('.orphan-file-entry');
                      var flashWarning = btn.closest('.flash.warning');
                      
                      if (entry) {
                        entry.remove();
                      }
                      
                      if (flashWarning && !flashWarning.querySelector('.orphan-file-entry')) {
                        flashWarning.remove();
                      }
                    }
                  } else if (data.failed && data.failed.length > 0) {
                    var errorMsg = data.failed.map(function(f) { 
                        return f.file + ': ' + (f.error || 'Unknown error'); 
                    }).join('\\n');
                    alert(i18n.fix_failed + '\\n' + errorMsg);
                    
                    btn.removeAttribute('data-working');
                    btn.style.opacity = '1';
                    btn.innerHTML = '✓';
                  } else {
                    alert('Error: ' + (data.error || 'Unknown error'));
                    btn.removeAttribute('data-working');
                    btn.style.opacity = '1';
                    btn.innerHTML = '✓';
                  }
                })
                .catch(function(err) {
                  alert('Error: ' + err.message);
                  btn.removeAttribute('data-working');
                  btn.style.opacity = '1';
                  btn.innerHTML = '✓';
                });
              });
              
              return btn;
            }
            
            document.addEventListener('DOMContentLoaded', function() {
              var flashWarning = document.querySelector('.flash.warning');
              if (!flashWarning || !filesData || filesData.length === 0) return;
              
              // Prevent duplicate injection
              if (flashWarning.querySelector('.fix-file-btn')) return;

              filesData.forEach(function(fileInfo) {
                var filename = fileInfo.file;
                var safeId = fileInfo.id;
                var type = fileInfo.type; // 'wiki' or 'attachment'
                
                var btn = createFixButton(filename, type);
                
                // Find our wrapped span using safeId
                var selector = '.orphan-file-entry[data-file-id="' + safeId + '"]';
                var entry = flashWarning.querySelector(selector);
                
                if (entry) {
                   btn.innerHTML = '✓';
                   entry.appendChild(btn);
                } else {
                   // Fallback for cases where server-side wrapping might have missed something
                   console.log('RedmineSubwikifiles: Span for ' + filename + ' (' + safeId + ') not found. Falling back to text search.');
                   
                   var walker = document.createTreeWalker(flashWarning, NodeFilter.SHOW_TEXT, null, false);
                   var node;
                   while(node = walker.nextNode()) {
                     var text = node.nodeValue;
                     var index = text.indexOf(filename);
                     if (index >= 0) {
                        // Greedily look for following error message in parentheses: " (missing ...)"
                        var remainingText = text.substring(index + filename.length);
                        var errorMatch = remainingText.match(/^ \([^)]+\)/);
                        var wrapLength = filename.length + (errorMatch ? errorMatch[0].length : 0);
                        
                        var filenameNode = node.splitText(index);
                        var nextPart = filenameNode.splitText(wrapLength);
                        
                        var container = document.createElement('span');
                        container.className = 'orphan-file-entry';
                        if (safeId) container.setAttribute('data-file-id', safeId);
                        
                        container.appendChild(filenameNode);
                        container.appendChild(btn);
                        
                        node.parentNode.insertBefore(container, nextPart);
                        break;
                     }
                   }
                }
              });
            });
          })();
      JS
      
      js_code.html_safe
    end
    
    def build_folder_js(controller)
      return '' unless controller
      
      # Get project from controller context
      project = controller.instance_variable_get(:@project)
      
      # Determine context
      is_projects_list = controller.controller_name == 'projects' && controller.action_name == 'index'
      is_new_project_page = controller.controller_name == 'projects' && controller.action_name == 'new'
      
      # NEW SCOPE RESTRICTION: Only offer folders if we are on /projects or under a specific project
      unless project || is_projects_list || is_new_project_page
        Rails.logger.debug "RedmineSubwikifiles: Skipping folder notice (not on a projects page)"
        return ''
      end
      
      Rails.logger.info "RedmineSubwikifiles: build_folder_js called. Context: proj_list=#{is_projects_list}, new_proj=#{is_new_project_page}, project=#{project&.identifier}"
      
      all_folders = []
      missing_projects_to_check = []
      
      # FIX SCOPE: 
      # If we are in a project context, we ONLY scan that project's subfolders.
      # Global scanning is only done if we are on the project list or if user is admin.
      
      if project && !project.new_record?
        # Scenario A: Project Context -> Only scan this project
        if User.current.allowed_to?(:manage_subwikifiles, project) || User.current.admin?
          folder_scanner = RedmineSubwikifiles::FolderScanner.new(project)
          project_folders = folder_scanner.scan_all_folders
          project_folders.each do |f|
            f[:parent_project_id] = project.identifier
          end
          all_folders.concat(project_folders)
          missing_projects_to_check.concat([project] + project.children.active.to_a)
        end
      elsif is_projects_list || is_new_project_page
        # Scenario B: Global Context / Project List -> Scan global and/or all projects
        
        # 1. Scan Global
        if User.current.admin? || User.current.allowed_to?(:add_project, nil, global: true)
          folder_scanner = RedmineSubwikifiles::FolderScanner.new(nil)
          global_folders = folder_scanner.scan_all_folders
          global_folders.each do |f|
            f[:parent_project_id] = nil
          end
          all_folders.concat(global_folders)
        end
        
        # 2. Scan all projects if on index (expensive, so only done here)
        if is_projects_list
          globally_enabled = Setting.plugin_redmine_subwikifiles['enabled']
          Project.active.each do |proj|
            has_module = proj.module_enabled?(:redmine_subwikifiles)
            next unless has_module || globally_enabled
            next unless User.current.allowed_to?(:manage_subwikifiles, proj) || User.current.admin?
            
            p_scanner = RedmineSubwikifiles::FolderScanner.new(proj)
            p_folders = p_scanner.scan_all_folders
            p_folders.each { |f| f[:parent_project_id] = proj.identifier }
            all_folders.concat(p_folders)
            missing_projects_to_check << proj
          end
        end
      end

      all_missing = RedmineSubwikifiles::FolderScanner.scan_missing_folders(missing_projects_to_check.uniq)
      
      Rails.logger.info "RedmineSubwikifiles: Total folders found: #{all_folders.count}, missing: #{all_missing.count}"
      return '' if all_folders.empty? && all_missing.empty?
      
      parent_ids = (all_folders.map { |f| f[:parent_project_id] } + all_missing.map { |m| m[:parent_project_id] }).compact.uniq
      project_names = Project.where(identifier: parent_ids).pluck(:identifier, :name).to_h
      t = ->(k, **o) { I18n.t("redmine_subwikifiles.folder_ui.#{k}", **o) }

      format_summaries = lambda do |c|
        tree_parts = []
        tree_parts << t.(:count_subprojects, count: c[:subprojects]) if c[:subprojects].to_i > 0
        tree_parts << t.(:count_pages, count: c[:pages]) if c[:pages].to_i > 0
        tree_parts << t.(:count_files, count: c[:files]) if c[:files].to_i > 0
        summary_tree = tree_parts.any? ? tree_parts.join(' · ') : t.(:count_empty)

        only_parts = []
        only_parts << t.(:count_pages, count: c[:direct_pages]) if c[:direct_pages].to_i > 0
        only_parts << t.(:count_files, count: c[:direct_files]) if c[:direct_files].to_i > 0
        summary_only = only_parts.any? ? only_parts.join(' · ') : t.(:count_empty)
        [summary_tree, summary_only]
      end

      folder_data = all_folders.map do |f|
        safe_id = Base64.strict_encode64("#{f[:parent_project_id] || 'global'}-#{f[:name]}").gsub(/[^a-zA-Z0-9]/, '')
        c = f[:counts] || RedmineSubwikifiles::FolderScanner.summarize_tree(f[:path])
        summary_tree, summary_only = format_summaries.call(c)

        {
          id: safe_id,
          name: f[:name],
          path: f[:path],
          project_id: f[:parent_project_id],
          project_name: project_names[f[:parent_project_id]],
          counts: c,
          summary_tree: summary_tree,
          summary_only: summary_only
        }
      end

      missing_data = all_missing.map do |m|
        c = m[:counts]
        summary_tree, summary_only = format_summaries.call(c)
        {
          project_id: m[:project_id],
          name: m[:name],
          path: m[:path],
          parent_project_id: m[:parent_project_id],
          parent_project_name: project_names[m[:parent_project_id]],
          counts: c,
          summary_tree: summary_tree,
          summary_only: summary_only
        }
      end

      # Icons/buttons rendered like Redmine's own links so every theme styles them
      view = controller.view_context
      icon = ->(name, label) { view.respond_to?(:sprite_icon) ? view.sprite_icon(name, label).to_s : ERB::Util.html_escape(label) }
      only_parent = folder_data.map { |f| f[:project_id] }.uniq
      title =
        if folder_data.empty?
          ''
        elsif only_parent.size == 1 && only_parent.first
          t.(:title_project, count: folder_data.size, project: project_names[only_parent.first])
        else
          t.(:title_global, count: folder_data.size)
        end
      missing_title = missing_data.any? ? t.(:missing_title, count: missing_data.size) : ''
      ui = {
        title: title,
        missing_title: missing_title,
        create: t.(:create),
        create_html: icon.('add', t.(:create)),
        restore_html: icon.('reload', t.(:restore)),
        ignore_html: icon.('close', t.(:ignore)),
        folder_html: view.respond_to?(:sprite_icon) ? view.sprite_icon('folder').to_s : '',
        scope_only: t.(:scope_only),
        scope_tree: t.(:scope_tree),
        scope_tip_only: t.(:scope_tip_only),
        scope_tip_tree: t.(:scope_tip_tree),
        create_tip_global: t.(:create_tip_global),
        create_tip_sub: t.(:create_tip_sub),
        restore_tip: t.(:restore_tip),
        dismiss_tip: t.(:dismiss_tip),
        ignore_tip: t.(:ignore_tip),
        in_project: t.(:in_project),
        created: t.(:created),
        created_subprojects: t.(:created_subprojects),
        restored: t.(:restored),
        dismissed: t.(:dismissed),
        ignored: t.(:ignored),
        working: t.(:working),
        error: t.(:error)
      }

      js_code = <<~JS
        /* RedmineSubwikifiles: new & missing folder prompts */
        (function() {
          if (window.swFolderPrompt) return;
          window.swFolderPrompt = true;
          var folders = #{folder_data.to_json};
          var missing = #{missing_data.to_json};
          var ui = #{ui.to_json};

          function esc(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); }
          function fmt(s, v) { return String(s || '').replace(/%\\{(\\w+)\\}/g, function (_, k) { return v[k] != null ? v[k] : ''; }); }

          function projectContext(f) {
            if (f.project_id) return f.project_id;
            var parts = location.pathname.split('/'), idx = parts.indexOf('projects');
            var p = idx >= 0 && parts.length > idx + 1 ? parts[idx + 1] : null;
            return (p === 'new' || p === 'wiki') ? null : p;
          }

          function post(url, body) {
            var meta = document.querySelector('meta[name="csrf-token"]');
            return fetch(url, {
              method: 'POST', credentials: 'same-origin',
              headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': meta ? meta.content : '' },
              body: JSON.stringify(body)
            }).then(function (r) { return r.json(); });
          }

          function addSidebarProject(name, identifier, parentIdentifier) {
            var sidebar = document.querySelector('#mini-wiki-sidebar');
            if (!sidebar) return;
            var targetUl;
            if (parentIdentifier) {
              var parentLink = sidebar.querySelector('a.type-project[href$="/projects/' + parentIdentifier + '"]');
              var parentLi = parentLink && parentLink.closest('li');
              if (!parentLi) return;
              var uls = Array.from(parentLi.children).filter(function (c) { return c.tagName === 'UL'; });
              targetUl = uls.length >= 2 ? uls[1] : (uls.length === 1 && uls[0].querySelector('a.type-project') ? uls[0] : null);
              if (!targetUl) { targetUl = document.createElement('ul'); parentLi.appendChild(targetUl); }
            } else {
              targetUl = sidebar.querySelector('.mini-wiki-sidebar-content > ul');
            }
            if (!targetUl) return;
            var li = document.createElement('li');
            li.className = 'expanded swf-newly-added';
            var iconHref = ((sidebar.querySelector('use') || { getAttribute: function () { return ''; } }).getAttribute('href') || '').split('#')[0] + '#icon--folder';
            li.innerHTML = '<div class="node-label-container"><span class="expand-icon-spacer"></span>' +
              '<a class="wiki-page-link type-project" href="/projects/' + esc(identifier) + '">' +
              '<svg class="subnav-icon subnav-icon-folder" aria-hidden="true"><use href="' + iconHref + '"></use></svg>' +
              '<span>' + esc(name) + '</span></a></div>';
            targetUl.appendChild(li);
            return li;
          }

          function addProjectsIndexEntry(name, identifier, parentIdentifier) {
            var board = document.querySelector('#projects-index');
            if (!board && !document.querySelector('table.list.projects')) {
              var nodata = document.querySelector('#content p.nodata');
              if (nodata) {
                board = document.createElement('div');
                board.id = 'projects-index';
                nodata.parentNode.replaceChild(board, nodata);
              }
            }
            if (board) {
              var linkHtml = '<a class="project leaf" href="/projects/' + esc(identifier) + '">' + esc(name) + '</a>';
              if (parentIdentifier) {
                var parentLink = board.querySelector('a.project[href$="/projects/' + parentIdentifier + '"]');
                var parentLi = parentLink && parentLink.closest('li');
                if (parentLi) {
                  var parentDiv = parentLi.querySelector(':scope > div');
                  if (parentDiv) {
                    var pLink = parentDiv.querySelector('a.project');
                    if (pLink) { pLink.classList.remove('leaf'); pLink.classList.add('parent'); }
                  }
                  var childUl = parentLi.querySelector(':scope > ul.projects');
                  if (!childUl) {
                    childUl = document.createElement('ul');
                    childUl.className = 'projects';
                    parentLi.appendChild(childUl);
                  }
                  var childLi = document.createElement('li');
                  childLi.className = 'child swf-newly-added';
                  childLi.innerHTML = '<div class="child">' + linkHtml + '</div>';
                  childUl.appendChild(childLi);
                  return childLi;
                }
              }
              var rootUl = board.querySelector('ul.projects.root');
              if (!rootUl) {
                var nodata = document.querySelector('#content p.nodata');
                if (nodata) nodata.parentNode.removeChild(nodata);
                rootUl = document.createElement('ul');
                rootUl.className = 'projects root';
                board.appendChild(rootUl);
              }
              var rootLi = document.createElement('li');
              rootLi.className = 'root swf-newly-added';
              rootLi.innerHTML = '<div class="root">' + linkHtml + '</div>';
              rootUl.appendChild(rootLi);
              return rootLi;
            }

            var tableBody = document.querySelector('table.list.projects tbody');
            if (tableBody) {
              var tr = document.createElement('tr');
              var cols = document.querySelectorAll('table.list.projects thead th').length || 1;
              if (parentIdentifier) {
                var pAnchor = tableBody.querySelector('td.name a[href$="/projects/' + parentIdentifier + '"]');
                var pRow = pAnchor && pAnchor.closest('tr');
                if (pRow) {
                  var m = pRow.className.match(/idnt-(\d+)/);
                  var lvl = m ? (+m[1] + 1) : 1;
                  tr.className = 'odd project child leaf idnt idnt-' + lvl + ' swf-newly-added';
                  var html = '<td class="name"><span href="/projects/' + esc(identifier) + '"><a class="project leaf" href="/projects/' + esc(identifier) + '">' + esc(name) + '</a></span></td>';
                  for (var c = 1; c < cols; c++) html += '<td></td>';
                  tr.innerHTML = html;
                  pRow.parentNode.insertBefore(tr, pRow.nextSibling);
                  return tr;
                }
              }
              tr.className = 'odd project root leaf swf-newly-added';
              var rowHtml = '<td class="name"><span><a class="project root leaf" href="/projects/' + esc(identifier) + '">' + esc(name) + '</a></span></td>';
              for (var k = 1; k < cols; k++) rowHtml += '<td></td>';
              tr.innerHTML = rowHtml;
              tableBody.appendChild(tr);
              return tr;
            }
            return null;
          }

          function removeProjectEntries(identifier) {
            var board = document.querySelector('#projects-index');
            if (board) {
              var link = board.querySelector('a.project[href$="/projects/' + identifier + '"]');
              var li = link && link.closest('li');
              if (li) {
                var ul = li.parentNode;
                ul.removeChild(li);
                if (ul && ul.classList.contains('projects') && !ul.classList.contains('root') && !ul.querySelector('li')) {
                  var parentLi = ul.closest('li');
                  ul.parentNode.removeChild(ul);
                  var pLink = parentLi && parentLi.querySelector(':scope > div a.project');
                  if (pLink) { pLink.classList.remove('parent'); pLink.classList.add('leaf'); }
                }
              }
            }
            var tableBody = document.querySelector('table.list.projects tbody');
            if (tableBody) {
              var tLink = tableBody.querySelector('td.name a[href$="/projects/' + identifier + '"]');
              var tr = tLink && tLink.closest('tr');
              if (tr && tr.parentNode) tr.parentNode.removeChild(tr);
            }
            var sidebar = document.querySelector('#mini-wiki-sidebar');
            if (sidebar) {
              var sLink = sidebar.querySelector('a.type-project[href$="/projects/' + identifier + '"]');
              var sLi = sLink && sLink.closest('li');
              if (sLi && sLi.parentNode) sLi.parentNode.removeChild(sLi);
            }
          }

          function finish(row) {
            var ul = row.parentNode;
            if (ul) ul.removeChild(row);
            if (ul && !ul.querySelector('.swf-folder')) {
              var prev = ul.previousElementSibling;
              if (prev && prev.classList.contains('swf-folder-title')) {
                prev.parentNode.removeChild(prev);
              }
              if (ul.parentNode) ul.parentNode.removeChild(ul);
            }
            var box = document.querySelector('.swf-folder-prompt');
            if (box && !box.querySelector('.swf-folder')) {
              if (box.parentNode) box.parentNode.removeChild(box);
            } else if (box) {
              var firstTitle = box.querySelector('.swf-folder-title');
              if (firstTitle) firstTitle.classList.remove('swf-folder-title-sep');
            }
          }

          function act(row, f, kind) {
            var actions = row.querySelector('.swf-folder-actions');
            if (actions.getAttribute('data-working')) return;
            actions.setAttribute('data-working', '1');
            var msg = row.querySelector('.swf-folder-msg');
            msg.textContent = ui.working;
            var ctx = projectContext(f);
            var base = ctx ? '/projects/' + encodeURIComponent(ctx) + '/subwikifiles/' : '/subwikifiles/';
            var url = base + (kind === 'create' ? 'create_subproject_from_folder' : 'orphan_folder');
            var recursive = row.getAttribute('data-recursive') !== '0';
            post(url, { folder_name: f.name, folder_path: f.path, recursive: recursive }).then(function (d) {
              if (!d.success) throw new Error(d.error || '?');
              finish(row);
              if (kind === 'create') {
                var list = (d.created_projects && d.created_projects.length) ? d.created_projects : [{ name: f.name, identifier: d.project_id, parent_identifier: ctx }];
                var firstAddedEl = null;
                list.forEach(function (p) {
                  var sEl = addSidebarProject(p.name, p.identifier, p.parent_identifier);
                  var pEl = addProjectsIndexEntry(p.name, p.identifier, p.parent_identifier);
                  if (!firstAddedEl) firstAddedEl = pEl || sEl;
                });
                if (firstAddedEl && firstAddedEl.scrollIntoView) {
                  setTimeout(function () {
                    firstAddedEl.scrollIntoView({ behavior: 'smooth', block: 'center' });
                  }, 60);
                }
              }
            }).catch(function (e) {
              actions.removeAttribute('data-working');
              msg.textContent = fmt(ui.error, { error: e.message });
              msg.classList.add('swf-folder-err');
            });
          }

          function actMissing(row, m, kind) {
            var actions = row.querySelector('.swf-folder-actions');
            if (actions.getAttribute('data-working')) return;
            actions.setAttribute('data-working', '1');
            var msg = row.querySelector('.swf-folder-msg');
            msg.textContent = ui.working;
            var url = '/projects/' + encodeURIComponent(m.project_id) + '/subwikifiles/' +
              (kind === 'restore' ? 'restore_project_folder' : 'dismiss_missing_project');
            var recursive = row.getAttribute('data-recursive') !== '0';
            post(url, { recursive: recursive }).then(function (d) {
              if (!d.success) throw new Error(d.error || '?');
              if (kind !== 'restore') {
                var removed = d.removed_projects || [m.project_id];
                removed.forEach(function (id) { removeProjectEntries(id); });
                var parts = location.pathname.split('/'), idx = parts.indexOf('projects');
                var currentProj = idx >= 0 && parts.length > idx + 1 ? parts[idx + 1] : null;
                if (currentProj && removed.indexOf(currentProj) >= 0) {
                  location.href = m.parent_project_id ? ('/projects/' + encodeURIComponent(m.parent_project_id)) : '/projects';
                  return;
                }
              }
              finish(row);
            }).catch(function (e) {
              actions.removeAttribute('data-working');
              msg.textContent = fmt(ui.error, { error: e.message });
              msg.classList.add('swf-folder-err');
            });
          }

          function buildScopeChoice(item) {
            var hasSub = item.counts && item.counts.subprojects > 0;
            if (!hasSub) return '';
            return '<span class="swf-folder-scope">' +
              '<button type="button" data-rec="0" title="' + esc(ui.scope_tip_only) + '">' + esc(ui.scope_only) + '</button>' +
              '<button type="button" data-rec="1" class="swf-on" title="' + esc(fmt(ui.scope_tip_tree, { count: item.counts.subprojects })) + '">' +
                esc(fmt(ui.scope_tree, { count: item.counts.subprojects })) + '</button>' +
            '</span>';
          }

          function bindScopeToggle(row, item) {
            var statsEl = row.querySelector('.swf-folder-stats');
            Array.prototype.forEach.call(row.querySelectorAll('.swf-folder-scope button'), function (b) {
              b.onclick = function () {
                var rec = b.getAttribute('data-rec') === '1';
                row.setAttribute('data-recursive', rec ? '1' : '0');
                Array.prototype.forEach.call(row.querySelectorAll('.swf-folder-scope button'), function (x) {
                  x.classList.toggle('swf-on', x === b);
                });
                if (statsEl) statsEl.textContent = '(' + (rec ? item.summary_tree : item.summary_only) + ')';
              };
            });
          }

          function inject() {
            if (document.querySelector('.swf-folder-prompt')) return;
            var cnt = document.querySelector('#content');
            if (!cnt) return;
            var box = document.createElement('div');
            box.className = 'flash warning swf-folder-prompt';
            var html = '';

            if (folders.length > 0) {
              var multiParent = folders.some(function (f) { return f.project_id !== folders[0].project_id; });
              html += '<div class="swf-folder-title">' + esc(ui.title) + '</div><ul class="swf-folder-list">';
              folders.forEach(function (f, i) {
                var hasSub = f.counts && f.counts.subprojects > 0;
                var tip = f.project_id ? fmt(ui.create_tip_sub, { name: f.name, project: f.project_name || f.project_id }) : fmt(ui.create_tip_global, { name: f.name });
                html += '<li class="swf-folder swf-folder-new" data-i="' + i + '" data-recursive="' + (hasSub ? '1' : '0') + '">' +
                  '<span class="swf-folder-name" title="' + esc(f.path) + '">' + ui.folder_html + esc(f.name) + '</span>' +
                  '<span class="swf-folder-stats">(' + esc(hasSub ? f.summary_tree : f.summary_only) + ')</span>' +
                  (multiParent && f.project_id ? '<span class="swf-folder-parent">' + esc(fmt(ui.in_project, { project: f.project_name || f.project_id })) + '</span>' : '') +
                  '<span class="swf-folder-actions">' +
                    buildScopeChoice(f) +
                    '<button type="button" class="swf-folder-create" title="' + esc(tip) + '">' + ui.create_html + '</button>' +
                    '<a href="#" class="icon icon-close swf-folder-ignore" title="' + esc(ui.ignore_tip) + '">' + ui.ignore_html + '</a>' +
                  '</span><span class="swf-folder-msg"></span></li>';
              });
              html += '</ul>';
            }

            if (missing.length > 0) {
              html += '<div class="swf-folder-title' + (folders.length > 0 ? ' swf-folder-title-sep' : '') + '">' + esc(ui.missing_title) + '</div><ul class="swf-folder-list">';
              missing.forEach(function (m, i) {
                var hasSub = m.counts && m.counts.subprojects > 0;
                var rTip = fmt(ui.restore_tip, { name: m.name });
                var dTip = fmt(ui.dismiss_tip, { name: m.name });
                html += '<li class="swf-folder swf-folder-missing" data-mi="' + i + '" data-recursive="' + (hasSub ? '1' : '0') + '">' +
                  '<span class="swf-folder-name" title="' + esc(m.path) + '">' + ui.folder_html + esc(m.name) + '</span>' +
                  '<span class="swf-folder-stats">(' + esc(hasSub ? m.summary_tree : m.summary_only) + ')</span>' +
                  (m.parent_project_id ? '<span class="swf-folder-parent">' + esc(fmt(ui.in_project, { project: m.parent_project_name || m.parent_project_id })) + '</span>' : '') +
                  '<span class="swf-folder-actions">' +
                    buildScopeChoice(m) +
                    '<button type="button" class="swf-folder-create swf-folder-restore" title="' + esc(rTip) + '">' + ui.restore_html + '</button>' +
                    '<a href="#" class="icon icon-close swf-folder-ignore swf-folder-dismiss" title="' + esc(dTip) + '">' + ui.ignore_html + '</a>' +
                  '</span><span class="swf-folder-msg"></span></li>';
              });
              html += '</ul>';
            }

            box.innerHTML = html;
            var projectsIdx = cnt.querySelector('#projects-index');
            if (projectsIdx && projectsIdx.parentNode === cnt) {
              cnt.insertBefore(box, projectsIdx);
            } else {
              cnt.insertBefore(box, cnt.firstChild);
            }
            Array.prototype.forEach.call(box.querySelectorAll('.swf-folder-new'), function (row) {
              var f = folders[+row.getAttribute('data-i')];
              bindScopeToggle(row, f);
              row.querySelector('.swf-folder-create').onclick = function () { act(row, f, 'create'); };
              row.querySelector('.swf-folder-ignore').onclick = function (e) { e.preventDefault(); act(row, f, 'ignore'); };
            });
            Array.prototype.forEach.call(box.querySelectorAll('.swf-folder-missing'), function (row) {
              var m = missing[+row.getAttribute('data-mi')];
              bindScopeToggle(row, m);
              row.querySelector('.swf-folder-restore').onclick = function () { actMissing(row, m, 'restore'); };
              row.querySelector('.swf-folder-dismiss').onclick = function (e) { e.preventDefault(); actMissing(row, m, 'dismiss'); };
            });
          }

          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', inject);
          else inject();
        })();
      JS

      js_code.html_safe
    end

    # Layout only - colors, fonts, buttons and links come from Redmine / the theme
    # (box = Redmine's "flash warning", button = native button, ignore = icon link).
    def build_folder_css(controller)
      <<~CSS
        div.flash.swf-folder-prompt { padding: 10px 14px; }
        div.flash.swf-folder-prompt svg.icon-svg { margin-left: 0; margin-right: 4px; vertical-align: -2px; }
        .swf-folder-prompt .swf-folder-title { font-weight: bold; margin-bottom: 6px; }
        .swf-folder-prompt .swf-folder-title-sep { margin-top: 8px; padding-top: 8px; border-top: 1px solid rgba(0,0,0,.12); }
        .swf-folder-prompt .swf-folder-list { list-style: none; margin: 0; padding: 0; }
        .swf-folder-prompt .swf-folder { display: flex; align-items: center; flex-wrap: wrap; gap: 12px; padding: 4px 0; }
        .swf-folder-prompt .swf-folder-name { display: inline-flex; align-items: center; gap: 4px; font-weight: 600; }
        .swf-folder-prompt .swf-folder-name svg { width: 16px; height: 16px; margin: 0; }
        .swf-folder-prompt .swf-folder-stats { opacity: .85; font-size: 0.92em; font-weight: normal; }
        .swf-folder-prompt .swf-folder-parent { opacity: .75; font-size: 0.9em; }
        .swf-folder-prompt .swf-folder-actions { display: inline-flex; align-items: center; gap: 10px; }
        .swf-folder-prompt .swf-folder-scope { display: inline-flex; border: 1px solid rgba(0,0,0,.22); border-radius: 5px; overflow: hidden; }
        .swf-folder-prompt .swf-folder-scope button {
          border: 0; border-right: 1px solid rgba(0,0,0,.18); background: rgba(255,255,255,.75); color: #24292f;
          padding: 2px 8px; margin: 0; height: auto; line-height: 18px; border-radius: 0; box-shadow: none;
          font: inherit; font-size: 11px; cursor: pointer;
        }
        .swf-folder-prompt .swf-folder-scope button:last-child { border-right: 0; }
        .swf-folder-prompt .swf-folder-scope button.swf-on { background: #0969da; color: #fff; font-weight: 600; }
        .swf-folder-prompt .swf-folder-create { display: inline-flex; align-items: center; gap: 4px; margin: 0; padding: 3px 10px; cursor: pointer; }
        .swf-folder-prompt .swf-folder-create svg { width: 14px; height: 14px; margin: 0; }
        .swf-folder-prompt .swf-folder-ignore { display: inline-flex; align-items: center; gap: 4px; }
        .swf-folder-prompt .swf-folder-ignore svg { width: 14px; height: 14px; margin: 0; }
        .swf-folder-prompt .swf-folder-msg { opacity: .8; font-size: 0.9em; }
        .swf-folder-prompt .swf-folder-msg.swf-folder-err { opacity: 1; font-weight: 600; }
        .swf-folder-prompt .swf-folder-done .swf-folder-name { opacity: .6; }
        .swf-folder-prompt .swf-folder-actions[data-working] { opacity: .5; pointer-events: none; }
        #projects-index ul.projects li.root.swf-newly-added {
          background-color: #fff8db !important;
          border-color: #e6c24b !important;
          box-shadow: 0 0 0 2px rgba(230, 194, 75, 0.28);
        }
        #projects-index ul.projects li.root:not(.swf-newly-added) li.child.swf-newly-added > div.child {
          background-color: #fff8db;
          border-radius: 4px;
          padding: 1px 6px;
          display: inline-block;
        }
        table.list.projects tr.swf-newly-added td {
          background-color: #fff8db !important;
        }
        #mini-wiki-sidebar li.swf-newly-added > .node-label-container {
          background-color: rgba(230, 194, 75, 0.28);
          border-radius: 4px;
        }
      CSS
    end
  end
end
