# Changelog

All notable changes to this project will be documented in this file.

This project adheres to [Semantic Versioning](https://semver.org).

This file is auto-generated so please do not edit it.

----
## [1.4.0] - Dec  2, 2026
7efc8e1
### Features
-  load StateChangeCallback as a RuboCop and Standard plugin, release 1.4.0 (#72)
-  add HasStateMachine/StateChangeCallback cop (#71)
-  add a static index of state machine models (#70)
----
## [1.3.2] - Nov 20, 2026
e5b9663
### Bug Fixes
- * Index `has_state_machine` state attribute readers, literal `states:` predicates (including `.freeze` arrays, `prefix:`, and `suf `), and custom `workflow_namespace:` declarations directly during Ruby LSP indexing, evicting entries on file re-index and deletion.
### Features
-  return StringInquirer from state and previous_state (#68)
----
## [1.3.1] - Oct 22, 2026
dd7b04d
### Bug Fixes
-  defer after_transition_commit until the real outermost commit (#67)
----
## [1.3.0] - Oct  1, 2026
de4385b
### Bug Fixes
- - A `pre ` option (accepting `true`, a string/symbol, or `false`/`nil`) controls the scope and predicate names for each machine, preventing collisions between machines that share state names.
### Features
-  add support for multiple state machines on a single model (#66)
----
## [1.2.2] - Jul 14, 2026
3c14ef9

----
## [1.2.1] - Jul 13, 2026
357be9a
### Bug Fixes
-  defer after_transition_commit callbacks until the outermost transaction commits (#64)
----
## [1.2.0] - Jun 24, 2026
f1b636c
### Bug Fixes
-  modernize local and ci tooling for test matrix reliability (#57)
### Features
-  add native add-on for ruby-lsp support in workflows (#58)
----
## [1.1.0] - Jun  9, 2026
762bfb0
### Features
-  add after_transition_commit hook (#55)
----
## [1.0.0] - Apr 24, 2025
9180eb2
### Bug Fixes
-  add state errors to object in ensure block (#52)
### Changes
-  Bump rexml from 3.2.4 to 3.4.1 (#29)
### Features
-  add transients option for state classes (#54)
-  expose the can_transition? method for public use (#51)
### Removed
-  deprecated transition_to state method (#53)
----
## [0.6.1] - Oct  9, 2024
5e1ebba
### Bug Fixes
-  Gotcha with validation order (#50)
----
## [0.6.0] - Jul 19, 2024
f6d785d

----
## [0.5.0] - Mar  8, 2023
b202e97
### Changes
- Return transaction success or failure (#48)
----
## [0.4.1] - Mar  2, 2023
9177760
### Bug Fixes
- Fix scopes with joins (#47)
----
## [0.4.0] - Apr  2, 2021
a8732b5
### Deprecations
- Deprecate HasStateMachine::State#transitions_to (#20)
### Features
- Add Transactional Transitions (#19)
----
## [0.3.3] - Jan 22, 2021
5d7a9ba
### Changes
- Bump Nokogiri (#18)
----
## [0.3.2] - Jan 22, 2021
a8f7199
### Changes
- Bump Nokogiri to 1.11.1 (#16)
----
## [0.3.1] - Jan 22, 2021
97e65ea
### Security
- Bump nokogiri from 1.10.10 to 1.11.0 (#15)
----
## [0.3.0] - Nov 22, 2020
70c3f2c
### Changes
- Update scope generation to check if ActiveRecord is defined (#14)
----
## [0.2.0] - Nov  4, 2020
972527f
### Features
- Add ability to access previous state in after_transition blocks (#5)
----
## [0.1.1] - Oct 29, 2020
40c0ae3
### Bug Fixes
- Fix HasStateMachine#transition_to always returning false (#12)
----
## [0.1.0] - Oct 21, 2020
9d903cb
### Features
- Add binstub for publishing gem (#10)
- Add ability to auto-generate a changelog (#8)
----