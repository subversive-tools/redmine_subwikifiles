module RedmineSubwikifiles
  # Scans for unassigned folders within a project's base directory.
  # Unassigned folders are those that do not have a .project metadata file.
  class FolderScanner
    attr_reader :project
    
    def initialize(project = nil)
      @project = project
      @is_global = project.nil?
      
      # Fetch base path from settings, default to /var/lib/redmine/wiki_files if not set
      @base_path = RedmineSubwikifiles.base_path
      
      if @is_global
        @project_path = @base_path
      else
        @project_path = FileStorage.new(project).project_path
      end
    end
    
    # Scans for child directories in the project root that are not active subprojects.
    # @return [Array<Hash>] An array of folder detail hashes.
    def scan_all_folders
      return [] unless Dir.exist?(@project_path)
      
      unassigned = []
      
      Dir.foreach(@project_path) do |entry|
        next if entry.start_with?('.')
        next if entry.end_with?('.md')
        next if ['_orphaned', '_attachments'].include?(entry)
        
        full_path = File.join(@project_path, entry)
        next unless Dir.exist?(full_path)
        
        # Check if this folder is assigned to an existing active project in Redmine.
        # Folders with a stale .project file from a deleted project are treated as unassigned
        # so Redmine asks again when a deleted/ignored folder is moved back.
        next if assigned_to_active_project?(full_path, entry)

        # It's a truly unassigned folder
        unassigned << {
          path: full_path,
          name: entry,
          parent_project: @project,
          misplaced: false,
          relative_path: entry,
          depth: 0,
          counts: self.class.summarize_tree(full_path)
        }
      end
      
      unassigned
    end

    # Scans a list of active projects for missing filesystem folders.
    # Distinguishes between:
    # - Projects that never had a folder at the current path (e.g. newly created in Redmine or
    #   newly enabled): their folder is initialized automatically on disk without bothering the user.
    # - Projects whose folder previously existed on disk (tracked in KnownFile) and was deleted:
    #   returns the top-most missing project of any hierarchy so the user is asked whether to restore or dismiss.
    def self.scan_missing_folders(projects)
      candidates = []

      projects.each do |proj|
        next unless RedmineSubwikifiles.enabled_for?(proj)
        folder_path = FileStorage.new(proj).project_path

        if Dir.exist?(folder_path)
          project_file = File.join(folder_path, '.project')
          FileStorage.write_project_metadata(folder_path, proj) unless File.exist?(project_file)
          KnownFile.remember_project(proj, folder_path) if defined?(KnownFile) && KnownFile.respond_to?(:remember_project)
          next
        end

        if defined?(KnownFile) && KnownFile.respond_to?(:had_project_folder?) && KnownFile.had_project_folder?(proj, folder_path)
          candidates << proj
        else
          # Never had a folder at folder_path yet (e.g. just created in Redmine) -> initialize silently
          initialize_new_project_folder(proj, folder_path)
        end
      end

      missing_ids = candidates.map(&:id).to_set

      candidates.reject { |proj| proj.parent_id && missing_ids.include?(proj.parent_id) }.map do |proj|
        {
          project: proj,
          project_id: proj.identifier,
          name: proj.name,
          path: FileStorage.new(proj).project_path,
          parent_project_id: proj.parent&.identifier,
          counts: summarize_project_tree(proj)
        }
      end
    end

    # Initializes the filesystem folder, .project metadata, Git repository, and any existing
    # wiki pages for a Redmine project that did not have a folder at folder_path yet.
    def self.initialize_new_project_folder(proj, folder_path)
      FileUtils.mkdir_p(folder_path)
      FileStorage.write_project_metadata(folder_path, proj)
      begin
        GitBackend.new(proj)
      rescue => e
        Rails.logger.warn "RedmineSubwikifiles: Failed to init Git for #{proj.identifier}: #{e.message}"
      end

      if proj.wiki
        proj.wiki.pages.includes(:content, :attachments).each do |page|
          next unless page.content
          page.content.write_to_md_file_with_frontmatter
        end
      end
      Rails.logger.info "RedmineSubwikifiles: Auto-initialized folder for project #{proj.identifier} at #{folder_path}"
    rescue => e
      Rails.logger.warn "RedmineSubwikifiles: Could not auto-initialize folder for #{proj.identifier}: #{e.message}"
    end

    # Counts active subprojects, wiki pages, and wiki attachments for an existing Redmine project tree.
    def self.summarize_project_tree(proj)
      subprojects = proj.descendants.active.to_a
      direct_page_ids = proj.wiki ? proj.wiki.pages.pluck(:id) : []
      direct_files = direct_page_ids.any? ? Attachment.where(container_type: 'WikiPage', container_id: direct_page_ids).count : 0

      all_page_ids = direct_page_ids.dup
      subprojects.each do |sub|
        all_page_ids.concat(sub.wiki.pages.pluck(:id)) if sub.wiki
      end
      total_files = all_page_ids.any? ? Attachment.where(container_type: 'WikiPage', container_id: all_page_ids).count : 0

      {
        subprojects: subprojects.size,
        pages: all_page_ids.size,
        files: total_files,
        direct_pages: direct_page_ids.size,
        direct_files: direct_files
      }
    end

    # Recursively counts subprojects (subfolders), wiki pages (.md files) and other files (attachments)
    # inside a candidate folder, and also counts the direct (top-level only) pages and files.
    # Skips hidden entries and _orphaned; traverses _attachments to count attachment files without counting it as a subproject.
    def self.summarize_tree(root_path)
      counts = { subprojects: 0, pages: 0, files: 0, direct_pages: 0, direct_files: 0 }
      return counts unless Dir.exist?(root_path)

      walk = lambda do |dir, is_root, in_attachments|
        Dir.foreach(dir) do |entry|
          next if entry.start_with?('.')
          next if entry == '_orphaned'

          full = File.join(dir, entry)
          if File.directory?(full)
            if entry == '_attachments'
              walk.call(full, is_root, true)
            else
              counts[:subprojects] += 1 unless in_attachments
              walk.call(full, false, in_attachments)
            end
          elsif File.file?(full)
            if !in_attachments && entry.end_with?('.md')
              counts[:pages] += 1
              counts[:direct_pages] += 1 if is_root
            else
              counts[:files] += 1
              counts[:direct_files] += 1 if is_root
            end
          end
        end
      rescue => e
        Rails.logger.warn "RedmineSubwikifiles: Could not inspect folder #{dir}: #{e.message}"
      end

      walk.call(root_path, true, false)
      counts
    end
    
    # Legacy method for backward compatibility
    def unassigned_folders
      scan_all_folders.map { |f| f[:name] }
    end
    
    private
    
    # Check whether a folder is linked to an existing active project in Redmine.
    def assigned_to_active_project?(folder_path, entry)
      meta_id = read_project_metadata_id(folder_path)
      if meta_id.present? && Project.active.exists?(identifier: meta_id)
        return true
      end

      identifier = entry.downcase.gsub(/[^a-z0-9\-]/, '-').gsub(/\-+/, '-').gsub(/^\-|\-$/, '')
      scope = @project ? @project.children.active : Project.active.where(parent_id: nil)
      matched = scope.where(identifier: identifier).or(scope.where(name: entry)).first
      matched ||= scope.detect { |p| FileStorage.sanitize_folder_name(p.name) == entry }
      return false unless matched

      # Heal stale .project metadata if it pointed to an outdated/mismatched id
      FileStorage.write_project_metadata(folder_path, matched) if meta_id.present?
      true
    end

    def read_project_metadata_id(folder_path)
      project_file = File.join(folder_path, '.project')
      return nil unless File.exist?(project_file)

      content = File.read(project_file, encoding: 'UTF-8')
      if content =~ /\A---\s*\n(.*?)\n---/m
        data = YAML.safe_load($1) || {}
        data['id'].to_s.strip.presence
      end
    rescue => e
      Rails.logger.warn "RedmineSubwikifiles: Could not read .project in #{folder_path}: #{e.message}"
      nil
    end
  end
end
