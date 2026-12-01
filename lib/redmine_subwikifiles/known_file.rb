module RedmineSubwikifiles
  # Registry of pages that already had a file (see db/migrate/001_create_subwikifiles_known_files.rb).
  class KnownFile < ActiveRecord::Base
    self.table_name = 'subwikifiles_known_files'

    def self.available?
      return @available if defined?(@available) && @available
      @available = table_exists?
    rescue => e
      Rails.logger.warn "RedmineSubwikifiles: known files registry unavailable: #{e.message}"
      false
    end

    # Records that the page has a file at path (only writes if new or moved)
    def self.remember(page, path)
      return unless available? && page&.id && path
      rec = find_or_initialize_by(page_id: page.id)
      return if rec.persisted? && rec.path == path.to_s
      rec.project_id = page.wiki&.project_id
      rec.path = path.to_s
      rec.synced_at = Time.now
      rec.save
    rescue => e
      Rails.logger.warn "RedmineSubwikifiles: could not remember file for page #{page&.id}: #{e.message}"
    end

    def self.forget(page)
      return unless available? && page&.id
      where(page_id: page.id).delete_all
    rescue => e
      Rails.logger.warn "RedmineSubwikifiles: could not forget page #{page&.id}: #{e.message}"
    end

    # True if the page had a file in the given project folder (i.e. it was deleted there).
    # A different folder (e.g. changed base path) does not count.
    def self.had_file_in?(page, project_path)
      return false unless available? && page&.id
      rec = find_by(page_id: page.id)
      return false unless rec
      File.dirname(rec.path) == project_path.to_s.chomp('/')
    rescue
      false
    end

    # Records that a project's folder (.project) exists on disk at folder_path.
    # Uses negative project.id as sentinel page_id so no additional table/migration is needed.
    def self.remember_project(project, folder_path)
      return unless available? && project&.id && folder_path.present?
      marker_path = File.join(folder_path.to_s.chomp('/'), '.project')
      rec = find_or_initialize_by(page_id: -project.id)
      return if rec.persisted? && rec.path == marker_path
      rec.project_id = project.id
      rec.path = marker_path
      rec.synced_at = Time.now
      rec.save
    rescue => e
      Rails.logger.warn "RedmineSubwikifiles: could not remember folder for project #{project&.id}: #{e.message}"
    end

    # True if the project previously had its folder (or any synced wiki file) at folder_path.
    # Distinguishes "folder was deleted on disk" from "brand-new project in Redmine whose folder was not created yet".
    def self.had_project_folder?(project, folder_path)
      return false unless available? && project&.id && folder_path.present?
      dir = folder_path.to_s.chomp('/')
      where(project_id: project.id).pluck(:path).any? do |p|
        File.dirname(p.to_s) == dir || p.to_s.start_with?("#{dir}/")
      end
    rescue
      false
    end
  end
end
