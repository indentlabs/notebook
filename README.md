# Notebook.ai

[![Tests](https://github.com/indentlabs/notebook/actions/workflows/tests.yml/badge.svg?branch=master)](https://github.com/indentlabs/notebook/actions/workflows/tests.yml)

## What is Notebook.ai?

See the [live website](https://notebook.ai/).

Notebook.ai is a set of tools for writers and roleplayers to create magnificent universes, and everything within them.

From a simple interface in your browser, on your phone, or on your tablet, you can do everything you'd ever want to do while creating your own little (or big!) world.

Notebook.ai is a writer's planning tool for creating anything from universes to characters, to plots, to individual items.

It is also meant to expand into many areas to benefit writers (and exciting to developers), including areas like:

- Automated revision services
- Structuring real-time natural language processing output into a semantically reusable state
- Decision-making algorithms for improving reading comprehension, reading level, accent-correction, and other real-time writing suggestions
- A knowledge graph of structured data in your universe, and an engine to manipulate it in awesome ways
- Machine learning on generating character and location names, suggesting realistic defaults (random or not), and more
- and tons more

## The Issue Tracker

If you are interested in helping out, check out the [issue tracker](https://github.com/indentlabs/notebook/issues). I've loaded it with tons of action-based, chunk-sized improvements that I think anyone familiar with Rails will be able to jump in and complete. Feel free to make suggestions, open issues, join discussions, or ask where you should look in the code to get started implementing something. :)

You'll notice there are **a lot** of issues in **a lot** of milestones. Call it feature creep, but I've separated every potential idea for full-fledged services into milestones that can be worked on completely independently of others. The features are (for the most part) without deadlines and in development simultaneously, meaning if you see a feature you would really like to use, you can make that feature happen by jumping directly into it and completing its issues.

TL;DR: Milestones are independent of each other, so work on whatever you want to see made!

## Installing the Notebook.ai development stack locally

Please see the [installation guide](https://github.com/indentlabs/notebook/wiki/Setup-Instructions) in the wiki for setup instructions.

## Testing

To run the tests, run `rails test` or `rails test path/to/test.rb`. The older RSpec specs run with `bundle exec rspec`.

## Deployment to notebook.ai

Deployment to the live production servers at [notebook.ai](https://notebook.ai) is only done by approved developers, and consists of:

1. Deploy from GitHub to staging (done only by approved developers)
2. Mirror data from live into staging
3. Run regression tests on the staging environment (`ruby script/smoke_check.rb https://staging-url`; see [docs/release_safety.md](docs/release_safety.md))
4. Deploy from staging to live (viewed at notebook.ai)

## Thanks

Feel free to get in touch if you have any questions, comments, or concerns! :)

(c) Andrew Brown 2016
