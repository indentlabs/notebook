# Rails 6.1 ran `yarn install` before every `assets:precompile`, and
# Webpacker 5 counts on that (it only adds its own install step for Rails
# older than 5.1). Rails 7.0 dropped the hook, which leaves webpack missing
# on a fresh checkout such as CI. This puts the 6.1 behaviour back.
# (yarn:install comes from Rails and is defined after this file loads; Rake
# looks prerequisites up by name when the task runs.)
if Rake::Task.task_defined?("assets:precompile")
  Rake::Task["assets:precompile"].enhance(["yarn:install"])
end
