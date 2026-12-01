cmake_minimum_required(VERSION 3.20)
project(BotfRemaster LANGUAGES CXX)

# Portable build of the deterministic simulation core and its scenario suites.
# The Unreal client consumes the same sources through SimulationBridge.cpp.
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

option(BOTF_WARNINGS_AS_ERRORS "Treat compiler warnings as errors" ON)
option(BOTF_SANITIZE "Build with AddressSanitizer and UndefinedBehaviorSanitizer" OFF)

set(BOTF_CORE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/game/Source/BotfSim)
set(BOTF_TEST_DIR ${CMAKE_CURRENT_SOURCE_DIR}/tests/scenarios)

if(MSVC)
    set(BOTF_WARN /W4 /permissive- /utf-8)
    if(BOTF_WARNINGS_AS_ERRORS)
        list(APPEND BOTF_WARN /WX)
    endif()
else()
    set(BOTF_WARN -Wall -Wextra)
    if(BOTF_WARNINGS_AS_ERRORS)
        list(APPEND BOTF_WARN -Werror)
    endif()
endif()

if(BOTF_SANITIZE AND NOT MSVC)
    add_compile_options(-fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer)
    add_link_options(-fsanitize=address,undefined)
endif()

# Schema-13 gameplay layer modules (GAMEPLAY-REMASTER.md). Keep this list in sync
# with game/Source/BOTFRemake/Private/SimulationBridge.cpp and Build-Simulation.ps1.
set(BOTF_CORE_SOURCES
    ${BOTF_CORE_DIR}/Simulation.cpp
    ${BOTF_CORE_DIR}/Rules.cpp
    ${BOTF_CORE_DIR}/Stations.cpp
    ${BOTF_CORE_DIR}/GalaxyFeatures.cpp
    ${BOTF_CORE_DIR}/GalacticEvents.cpp
    ${BOTF_CORE_DIR}/BuildTemplates.cpp
    ${BOTF_CORE_DIR}/Victory.cpp
    ${BOTF_CORE_DIR}/Chronicle.cpp
    ${BOTF_CORE_DIR}/Threats.cpp
    ${BOTF_CORE_DIR}/Scenarios.cpp)
add_library(botf_core STATIC ${BOTF_CORE_SOURCES})
target_include_directories(botf_core PUBLIC ${BOTF_CORE_DIR})
target_compile_options(botf_core PRIVATE ${BOTF_WARN})

add_executable(BotfSim ${BOTF_CORE_DIR}/Main.cpp)
add_library(botf_web_bridge STATIC ${CMAKE_CURRENT_SOURCE_DIR}/web/bridge/WebBridge.cpp) # Browser client bridge (remaster/web); compiled here to catch core API drift.
target_link_libraries(BotfSim PRIVATE botf_core)
target_compile_options(BotfSim PRIVATE ${BOTF_WARN})

enable_testing()

function(botf_suite name source)
    add_executable(${name} ${BOTF_TEST_DIR}/${source})
    target_link_libraries(${name} PRIVATE botf_core)
    target_compile_options(${name} PRIVATE ${BOTF_WARN})
    if(NOT MSVC)
        # Scenario suites keep diagnostic locals for readability.
        target_compile_options(${name} PRIVATE -Wno-unused-variable -Wno-unused-but-set-variable)
    endif()
    # Suites locate optional save fixtures relative to the working directory.
    add_test(NAME ${name} COMMAND ${name} WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures)
endfunction()

# F5 balance evidence: AI-vs-AI soak report on every preset (a report, not a suite: no add_test).
add_executable(BotfAiSoak ${BOTF_TEST_DIR}/AiSoakReport.cpp)
target_link_libraries(BotfAiSoak PRIVATE botf_core)
target_compile_options(BotfAiSoak PRIVATE ${BOTF_WARN})

botf_suite(BotfSimTests SimulationTests.cpp)
botf_suite(BotfTacticalTests TacticalCombatTests.cpp)
botf_suite(BotfSessionTests CampaignSessionTests.cpp)
botf_suite(BotfIntelligenceTests IntelligenceTests.cpp)
botf_suite(BotfDiplomacyTests DiplomacyTests.cpp)
botf_suite(BotfRemasterGameplayTests RemasterGameplayTests.cpp)
botf_suite(BotfSoakTests SoakTests.cpp)
botf_suite(BotfRunawayTests RunawayTests.cpp) # F5: Dominion War memory runaway (fixture dominion-war-7655-turn61.sav)
botf_suite(BotfHotseatTests HotseatTests.cpp) # Hotseat multiplayer core (MULTIPLAYER.md, 20 Nov 2026)
botf_suite(BotfConquestRulesTests ConquestRulesTests.cpp) # Simon 20 Nov 2026: conquest rulings C1 (joint landings), C4 (play on)
botf_suite(BotfPeaceCessionTests PeaceCessionTests.cpp) # Round 9 (22 Nov 2026): E3 worlds in peace deals (schema 27), E4 flagship rename, E5 per-power megaproject names, E2 invasion odds
botf_suite(BotfMuddTests MuddTests.cpp) # -mudd cheats (1 Dec 2026): the Cheat command, the flag gate, the cheated mark (schema 28)
set_tests_properties(BotfSoakTests PROPERTIES TIMEOUT 1800)
botf_suite(BotfCampaignDiplomacyTests CampaignDiplomacyTests.cpp)
botf_suite(BotfContentTests ContentTests.cpp) # Lane G: original text + minor-race roster
botf_suite(BotfPresetTests PresetTests.cpp) # M3-PRESETS (MOD-1): overlay packs, presets, lineup validation, schema-17 PACKS section
botf_suite(BotfModToolsTests ModToolsTests.cpp) # M3-MODTOOLS (MOD-10): user packs, packPart, validatePack, installUserPack, tamper and missing-pack refusals
botf_suite(BotfThreatTests ThreatTests.cpp) # M3-THREATS (MOD-5): threat actors, assimilation, schema-20 THREATS section
botf_suite(BotfGalaxyGenTests GalaxyGenTests.cpp) # M2-GEN: galaxy shapes, minor-race density, difficulty, GALAXY_SETUP save section
botf_suite(BotfBalanceTests BalanceTests.cpp) # M3-BALANCE (MOD-7): balance overlays, traits, AI policy, galaxy options, schema-24 STAR_TYPES
botf_suite(BotfDifficultyTests DifficultyTests.cpp) # MOD-7: difficulty tiers incl. Expert, AI against a fixed baseline
set_tests_properties(BotfBalanceTests PROPERTIES TIMEOUT 1800)
set_tests_properties(BotfDifficultyTests PROPERTIES TIMEOUT 2400)
# Schema-14 treaty integration, client queries and battle records (Lane H).
botf_suite(BotfIntegrationTests IntegrationTests.cpp)
set_tests_properties(BotfIntegrationTests PROPERTIES TIMEOUT 900)
# Expanded ship roster (docs/SHIP-ROSTER.md): data integrity, Classic isolation, SHIP_ROSTER section, AI adoption.
botf_suite(BotfShipRosterTests ShipRosterTests.cpp)
set_tests_properties(BotfShipRosterTests PROPERTIES TIMEOUT 900)
# Empire rules (docs/design/EMPIRE-RULES.md, schema 15): dilithium, programs, aftermath, minor conquest, guards.
botf_suite(BotfEmpireRulesTests EmpireRulesTests.cpp)
botf_suite(BotfQueueEstimateTests QueueEstimateTests.cpp) # Tester fixes 29 Nov 2026: queue ETA follows the resolver, paused states shown
target_link_libraries(BotfQueueEstimateTests PRIVATE botf_web_bridge botf_core)
set_tests_properties(BotfEmpireRulesTests PROPERTIES TIMEOUT 900)
# Empire slots (docs/design/EMPIRE-SLOTS.md, schema 17): lineups of two to eight majors, Dominion and Borg as majors, migration.
botf_suite(BotfEmpireSlotsTests EmpireSlotsTests.cpp)
set_tests_properties(BotfEmpireSlotsTests PROPERTIES TIMEOUT 900)
botf_suite(BotfDominionTests DominionTests.cpp) # MOD-3: Dominion overlay, race structures, new minors, schema-21 STRUCTURES section
botf_suite(BotfEconomyRulesTests EconomyRulesTests.cpp) # MOD-6: upgrades, shared morale, Protectorate, orders, crew experience, schema-23 ECONOMY_RULES section
set_tests_properties(BotfDominionTests PROPERTIES TIMEOUT 900)
# Campaign eras (docs/design/ERAS.md, schema 22): era gate, timeline year, research levels 11-14, ERAS section, per-era soaks.
botf_suite(BotfEraTests EraTests.cpp)
set_tests_properties(BotfEraTests PROPERTIES TIMEOUT 1800)
# Scenarios and extras (docs/design/SCENARIOS.md, schema 25): scenario format, secession, flagships, vendetta, 50-turn soaks.
botf_suite(BotfAiWarFoodTests AiWarFoodTests.cpp) # PLAYTEST-FEEDBACK 16 Nov 2026: AI rivalry (first war by turn 60 per preset and seed) and the early food trap (industry floor)
set_tests_properties(BotfAiWarFoodTests PROPERTIES TIMEOUT 1800)
botf_suite(BotfScenarioTests ScenarioTests.cpp)
set_tests_properties(BotfScenarioTests PROPERTIES TIMEOUT 1800)
