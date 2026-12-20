import Foundation
import Testing

@testable import StashMac

@Test func testDecodeRecipeDataWithConvertFromSnakeCase() throws {
    let json = """
    {
        "title": "Neapolitan Pizza Dough",
        "description": "Authentic crispy pizza crust.",
        "image_url": "https://example.com/pizza.jpg",
        "author": "Chef Mario",
        "source_url": "https://example.com/recipe",
        "yield": "2-3 dough balls",
        "prep_time": "15 mins",
        "cook_time": "10 mins",
        "total_time": "25 mins",
        "category": "Baking",
        "cuisine": "Italian",
        "ingredients": [
            {"text": "500g Tipo 00 flour", "section": "Dough"},
            {"text": "325ml warm water", "section": "Dough"}
        ],
        "instructions": [
            {"step_number": 1, "title": "Mix", "text": "Mix flour and water.", "section": "Dough"},
            {"step_number": 2, "text": "Knead for 10 minutes."}
        ],
        "nutrition": {
            "calories": "250 kcal"
        }
    }
    """

    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let recipe = try decoder.decode(RecipeData.self, from: Data(json.utf8))

    #expect(recipe.title == "Neapolitan Pizza Dough")
    #expect(recipe.imageURL == "https://example.com/pizza.jpg")
    #expect(recipe.sourceURL == "https://example.com/recipe")
    #expect(recipe.prepTime == "15 mins")
    #expect(recipe.cookTime == "10 mins")
    #expect(recipe.totalTime == "25 mins")
    #expect(recipe.ingredients.count == 2)
    #expect(recipe.ingredients[0].text == "500g Tipo 00 flour")
    #expect(recipe.instructions.count == 2)
    #expect(recipe.instructions[0].stepNumber == 1)
    #expect(recipe.instructions[0].title == "Mix")
    #expect(recipe.instructions[1].stepNumber == 2)
    #expect(recipe.nutrition?["calories"] == "250 kcal")
}

@Test func testExtractJSONLDRecipe() throws {
    let html = """
    <!DOCTYPE html>
    <html>
    <head>
        <script type="application/ld+json">
        {
            "@context": "https://schema.org",
            "@graph": [
                {
                    "@type": "Recipe",
                    "name": "Classic Margherita Pizza",
                    "description": "Crispy and airy dough topped with fresh basil.",
                    "recipeYield": ["2 pizzas", "2-3 servings"],
                    "prepTime": "PT20M",
                    "cookTime": "PT12M",
                    "recipeCategory": "Main Course",
                    "recipeCuisine": "Italian",
                    "recipeIngredient": [
                        "4 cups bread flour",
                        "1 tsp active dry yeast",
                        "1 1/2 cups warm water",
                        "1 tsp sea salt"
                    ],
                    "recipeInstructions": [
                        {"@type": "HowToStep", "text": "Dissolve yeast in warm water with sugar."},
                        {"@type": "HowToStep", "text": "Gradually add flour and knead for 10 minutes."},
                        {"@type": "HowToStep", "text": "Let rest for 1 hour until doubled in size."}
                    ],
                    "nutrition": {
                        "@type": "NutritionInformation",
                        "calories": "280 calories",
                        "proteinContent": "9 g"
                    }
                }
            ]
        }
        </script>
    </head>
    <body><h1>Classic Margherita Pizza</h1></body>
    </html>
    """

    let recipe = RecipeExtractor.extract(html: html, sourceURL: "https://example.com/margherita")
    #expect(recipe != nil)
    guard let recipe else { return }

    #expect(recipe.title == "Classic Margherita Pizza")
    #expect(recipe.description == "Crispy and airy dough topped with fresh basil.")
    #expect(recipe.prepTime == "20 mins")
    #expect(recipe.cookTime == "12 mins")
    #expect(recipe.cuisine == "Italian")
    #expect(recipe.ingredients.count == 4)
    #expect(recipe.instructions.count == 3)
    #expect(recipe.instructions[0].stepNumber == 1)
    #expect(recipe.instructions[0].text == "Dissolve yeast in warm water with sugar.")
    #expect(recipe.instructions[2].stepNumber == 3)
    #expect(recipe.nutrition?["calories"] == "280 calories")
}

@Test func testDurationParsing() {
    #expect(RecipeExtractor.parseDuration("PT15M") == "15 mins")
    #expect(RecipeExtractor.parseDuration("PT1H") == "1 hr")
    #expect(RecipeExtractor.parseDuration("PT1H30M") == "1 hr 30 mins")
    #expect(RecipeExtractor.parseDuration("PT2H45M") == "2 hrs 45 mins")
    #expect(RecipeExtractor.parseDuration("P1DT2H") == "1 day 2 hrs")
    #expect(RecipeExtractor.parseDuration("45 minutes") == "45 minutes")
}

@Test func testHTMLEntityUnescaping() {
    let unescaped = RecipeExtractor.unescapeHTML("Baker&#8217;s % &amp; 450&deg;F &frac12; cup")
    #expect(unescaped == "Baker's % & 450°F ½ cup")
}

@Test func testExtractJSONLDWithHowToSections() {
    let html = """
    <html><head><script type="application/ld+json">
    {
        "@context": "https://schema.org",
        "@type": "Recipe",
        "name": "Cinnamon Rolls",
        "recipeIngredient": ["3 cups flour", "1/4 cup sugar", "1 tbsp cinnamon"],
        "recipeInstructions": [
            {
                "@type": "HowToSection",
                "name": "Make the Dough",
                "itemListElement": [
                    {"@type": "HowToStep", "text": "Step 1: Combine warm milk and yeast."},
                    {"@type": "HowToStep", "text": "2. Mix in flour and knead until smooth."}
                ]
            },
            {
                "@type": "HowToSection",
                "name": "Assemble & Bake",
                "itemListElement": [
                    {"@type": "HowToStep", "name": "Roll & Cut", "text": "Roll out dough, spread cinnamon sugar, and slice into 12 rolls."}
                ]
            }
        ]
    }
    </script></head><body></body></html>
    """

    let recipe = RecipeExtractor.extract(html: html, sourceURL: "https://example.com/rolls")
    #expect(recipe != nil)
    guard let recipe else { return }

    #expect(recipe.title == "Cinnamon Rolls")
    #expect(recipe.instructions.count == 3)
    #expect(recipe.instructions[0].stepNumber == 1)
    #expect(recipe.instructions[0].section == "Make the Dough")
    #expect(recipe.instructions[0].text == "Combine warm milk and yeast.")
    #expect(recipe.instructions[1].stepNumber == 2)
    #expect(recipe.instructions[1].text == "Mix in flour and knead until smooth.")
    #expect(recipe.instructions[2].stepNumber == 3)
    #expect(recipe.instructions[2].section == "Assemble & Bake")
    #expect(recipe.instructions[2].title == "Roll & Cut")
}

@Test func testExtractMicrodataRecipe() {
    let html = """
    <html>
    <body>
        <div itemscope itemtype="https://schema.org/Recipe">
            <h1 itemprop="name">Garlic Butter Shrimp</h1>
            <p itemprop="description">Quick weeknight skillet shrimp.</p>
            <span itemprop="recipeYield">4 servings</span>
            <meta itemprop="prepTime" content="PT10M" />
            <meta itemprop="cookTime" content="PT8M" />
            <ul>
                <li itemprop="recipeIngredient">1 lb large shrimp, peeled and deveined</li>
                <li itemprop="recipeIngredient">4 tbsp unsalted butter</li>
                <li itemprop="recipeIngredient">4 cloves garlic, minced</li>
            </ul>
            <div itemprop="recipeInstructions">
                <p>1. Melt 2 tbsp butter in a large skillet over medium-high heat.</p>
                <p>2. Sear shrimp for 2 minutes per side until pink, then toss with garlic and remaining butter.</p>
            </div>
        </div>
    </body>
    </html>
    """

    let recipe = RecipeExtractor.extract(html: html, sourceURL: "https://example.com/shrimp")
    #expect(recipe != nil)
    guard let recipe else { return }

    #expect(recipe.title == "Garlic Butter Shrimp")
    #expect(recipe.yield == "4 servings")
    #expect(recipe.prepTime == "10 mins")
    #expect(recipe.cookTime == "8 mins")
    #expect(recipe.ingredients.count == 3)
    #expect(recipe.instructions.count == 2)
    #expect(recipe.instructions[0].text == "Melt 2 tbsp butter in a large skillet over medium-high heat.")
}

@Test func testExtractHeuristicsWPRM() {
    let html = """
    <html>
    <head><title>Lemon Vinaigrette - Test Kitchen</title></head>
    <body>
        <div class="wprm-recipe">
            <h2 class="wprm-recipe-name">Zesty Lemon Vinaigrette</h2>
            <div class="wprm-recipe-summary">Bright homemade salad dressing.</div>
            <ul>
                <li class="wprm-recipe-ingredient">1/4 cup fresh lemon juice</li>
                <li class="wprm-recipe-ingredient">1/2 cup extra-virgin olive oil</li>
                <li class="wprm-recipe-ingredient">1 tsp Dijon mustard</li>
            </ul>
            <ol>
                <li class="wprm-recipe-instruction-text">Whisk lemon juice and Dijon mustard together in a bowl.</li>
                <li class="wprm-recipe-instruction-text">Slowly drizzle in olive oil while whisking until emulsified.</li>
            </ol>
        </div>
    </body>
    </html>
    """

    let recipe = RecipeExtractor.extract(html: html, sourceURL: "https://example.com/vinaigrette")
    #expect(recipe != nil)
    guard let recipe else { return }

    #expect(recipe.title == "Zesty Lemon Vinaigrette")
    #expect(recipe.ingredients.count == 3)
    #expect(recipe.instructions.count == 2)
}

@Test func testExtractFromPlaintextDropsPreambleAndParsesSections() {
    let text = """
    Growing up in Vermont, we always made pancakes on snowy Sunday mornings.
    Here is my long story about why maple syrup is great and what pan I bought in 2018.

    # Fluffy Buttermilk Pancakes
    Prep Time: 10 mins
    Cook Time: 15 mins
    Total Time: 25 mins
    Servings: 4 servings

    Ingredients:
    For the Dry Mix:
    - 2 cups all-purpose flour
    - 2 tbsp granulated sugar
    - 2 tsp baking powder
    - 1/2 tsp baking soda

    For the Wet Mix:
    * 2 cups buttermilk
    * 2 large eggs
    * 1/4 cup melted butter

    Instructions:
    1. Whisk flour, sugar, baking powder, and baking soda in a large bowl.
    2. In a separate bowl, beat the buttermilk, eggs, and melted butter until combined.
    3. Fold the wet ingredients into the dry ingredients just until lumpy; do not overmix.
    4. Cook 1/3 cup scoops on a buttered griddle over medium heat until golden brown on both sides.

    Notes:
    This shouldn't be included in instructions.
    """

    let recipe = RecipeExtractor.extractFromPlaintext(text, fallbackTitle: "Fallback", sourceURL: "https://example.com/pancakes")
    #expect(recipe != nil)
    guard let recipe else { return }

    #expect(recipe.title == "Fluffy Buttermilk Pancakes")
    #expect(recipe.prepTime == "10 mins")
    #expect(recipe.cookTime == "15 mins")
    #expect(recipe.totalTime == "25 mins")
    #expect(recipe.yield == "4 servings")
    #expect(recipe.ingredients.count == 7)
    #expect(recipe.ingredients[0].section == "For the Dry Mix")
    #expect(recipe.ingredients[0].text == "2 cups all-purpose flour")
    #expect(recipe.ingredients[4].section == "For the Wet Mix")
    #expect(recipe.ingredients[4].text == "2 cups buttermilk")
    #expect(recipe.instructions.count == 4)
    #expect(recipe.instructions[0].stepNumber == 1)
    #expect(recipe.instructions[0].text == "Whisk flour, sugar, baking powder, and baking soda in a large bowl.")
    #expect(recipe.instructions[3].stepNumber == 4)
}

@Test func testNonRecipeReturnsNil() {
    let nonRecipeHTML = "<html><head><title>Go 1.24 Release Notes</title></head><body><h1>Go 1.24</h1><p>This release improves compiler performance.</p></body></html>"
    #expect(RecipeExtractor.extract(html: nonRecipeHTML) == nil)
    #expect(RecipeExtractor.extract(html: "") == nil)
    #expect(RecipeExtractor.extractFromPlaintext("Just a short note about groceries.") == nil)
    #expect(RecipeExtractor.extractFromPlaintext("") == nil)
}

@Test func testRecipeDataFormatting() {
    let populated = RecipeData(
        title: "Espresso Tonic",
        description: "Refreshing summer coffee drink.",
        yield: "1 glass",
        prepTime: "5 mins",
        ingredients: [
            RecipeIngredient(text: "150ml tonic water", section: "Base"),
            RecipeIngredient(text: "Double shot espresso", section: "Coffee"),
        ],
        instructions: [
            RecipeInstruction(stepNumber: 1, title: "Pour", text: "Fill glass with ice and pour tonic water."),
            RecipeInstruction(stepNumber: 2, text: "Slowly float the espresso on top."),
        ]
    )
    let md = populated.formattedMarkdown
    #expect(md.contains("# Espresso Tonic"))
    #expect(md.contains("## Ingredients"))
    #expect(md.contains("• 150ml tonic water"))
    #expect(md.contains("## Instructions"))
    #expect(md.contains("1. **Pour**: Fill glass with ice and pour tonic water."))

    let plain = populated.formattedIngredientsPlaintext
    #expect(plain.contains("[Base]"))
    #expect(plain.contains("• 150ml tonic water"))
    #expect(plain.contains("[Coffee]"))
}

@Test func testExtractJSONLDWithUnescapedControlCharacters() {
    // WordPress plugins occasionally emit literal unescaped newlines/tabs inside JSON-LD strings
    let html = """
    <html><head><script type="application/ld+json">
    {
        "@context": "https://schema.org",
        "@type": "Recipe",
        "name": "Rustic Sourdough
    Loaf",
        "description": "Crispy crust\tand open crumb.",
        "recipeIngredient": ["500g bread flour", "350g water", "100g starter", "10g salt"],
        "recipeInstructions": [
            {"@type": "HowToStep", "text": "Mix flour and water.
    Let autolyse for 45 minutes."},
            {"@type": "HowToStep", "text": "Add starter and salt, then perform stretch and folds."}
        ]
    }
    </script></head><body></body></html>
    """

    let recipe = RecipeExtractor.extract(html: html, sourceURL: "https://example.com/sourdough")
    #expect(recipe != nil)
    guard let recipe else { return }

    #expect(recipe.title == "Rustic Sourdough Loaf")
    #expect(recipe.description == "Crispy crust and open crumb.")
    #expect(recipe.ingredients.count == 4)
    #expect(recipe.instructions.count == 2)
    #expect(recipe.instructions[0].text == "Mix flour and water. Let autolyse for 45 minutes.")
}

@Test func testCookingWizardStepMentionsIngredient() {
    // 3-letter ingredients (egg, oil, ham, soy, rum) must match
    #expect(CookingWizardView.stepMentionsIngredient(
        stepText: "Whisk the eggs and oil together in a bowl.",
        ingredientLine: "2 large egg"
    ))
    #expect(CookingWizardView.stepMentionsIngredient(
        stepText: "Whisk the egg and olive oil together.",
        ingredientLine: "2 large eggs"
    ))
    #expect(CookingWizardView.stepMentionsIngredient(
        stepText: "Drizzle with sesame oil and soy sauce.",
        ingredientLine: "2 tbsp soy sauce"
    ))
    #expect(CookingWizardView.stepMentionsIngredient(
        stepText: "Fold in the diced ham and cheese.",
        ingredientLine: "1 cup diced ham"
    ))

    // Substring false-positives must NOT match (e.g. "our" or "pour" vs "pouring", or "ham" inside "champagne")
    #expect(!CookingWizardView.stepMentionsIngredient(
        stepText: "Slowly pour the warm water into the bowl while pouring steadily.",
        ingredientLine: "2 cups all-purpose flour"
    ))
    #expect(!CookingWizardView.stepMentionsIngredient(
        stepText: "Deglaze the pan with champagne.",
        ingredientLine: "4 oz smoked ham"
    ))

    // "salt and pepper" / seasoning pepper must match black pepper, NEVER jalapeño or bell pepper
    let step1 = "In a large bowl, add chickpeas, red onions, cherry tomatoes, jalapeños, cilantro and avocados. Stir together and set aside."
    let step2 = "For the dressing: in a small bowl, add olive oil, white wine vinegar, lime juice, minced garlic, salt and pepper. Whisk until combined."
    #expect(CookingWizardView.stepMentionsIngredient(
        stepText: step1,
        ingredientLine: "1 large jalapeño pepper (finely diced)"
    ))
    #expect(!CookingWizardView.stepMentionsIngredient(
        stepText: step1,
        ingredientLine: "1 pinch of black pepper"
    ))
    #expect(!CookingWizardView.stepMentionsIngredient(
        stepText: step2,
        ingredientLine: "1 large jalapeño pepper (finely diced)"
    ))
    #expect(!CookingWizardView.stepMentionsIngredient(
        stepText: step2,
        ingredientLine: "1 green bell pepper, diced"
    ))
    #expect(CookingWizardView.stepMentionsIngredient(
        stepText: step2,
        ingredientLine: "1 pinch of black pepper"
    ))

    // Transformative nouns ("garlic powder" vs "minced garlic") and competing qualifiers ("sesame oil" vs "olive oil")
    #expect(!CookingWizardView.stepMentionsIngredient(
        stepText: step2,
        ingredientLine: "1 teaspoon garlic powder"
    ))
    #expect(!CookingWizardView.stepMentionsIngredient(
        stepText: step2,
        ingredientLine: "1 tablespoon sesame oil"
    ))

    // Turkey Thai Lettuce Wraps: bound compound modifiers ("peanut sauce", "peanut butter"),
    // garnish role guard ("peanuts to garnish"), and sequential contiguous-cluster / gap pruning
    let thaiIngredients = [
        "1/4 cup creamy peanut butter",
        "2 tablespoons soy sauce",
        "2 tablespoons rice vinegar",
        "2 tablespoons water (see note 2)",
        "1 teaspoon sesame oil",
        "1 tablespoon lime juice",
        "1 tablespoon olive oil",
        "1 onion (finely chopped)",
        "3 cloves garlic (minced)",
        "1 tablespoon Thai red curry paste (see note 3)",
        "1 lb lean ground turkey (see note 4)",
        "1 cup carrots (shredded)",
        "romaine lettuce leaves",
        "green onions to garnish",
        "peanuts to garnish"
    ]
    let thaiSteps = [
        "Mix up peanut sauce- In a small jar or salad dressing shaker, add the peanut butter, soy sauce, rice vinegar, water, sesame oil and lime juice. Shake it up until smooth.",
        "Cook the aromatics- (1) Heat oil in a large pan and add the onions, garlic and Thai red curry paste. Stir until red curry paste is heated through and mixed in evenly with the onions (2-3 minutes).",
        "Turkey- Add the ground turkey and cook, breaking it up with a spatula, for 5-7 minutes, until no pink remains and the turkey is cooked through.",
        "Carrots & sauce- Add shredded carrots and peanut sauce to the pan and stir to combine.",
        "Serve in romaine lettuce leaves and garnish with green onions and peanuts."
    ]

    let step1Matched = CookingWizardView.matchedIngredientIndices(stepIndex: 0, steps: thaiSteps, ingredients: thaiIngredients)
    #expect(step1Matched == Set([0, 1, 2, 3, 4, 5]))
    #expect(!step1Matched.contains(14)) // "peanuts to garnish" must NOT match Step 1

    let step2Matched = CookingWizardView.matchedIngredientIndices(stepIndex: 1, steps: thaiSteps, ingredients: thaiIngredients)
    #expect(step2Matched == Set([6, 7, 8, 9]))
    #expect(!step2Matched.contains(4))  // "sesame oil" already used in Step 1
    #expect(!step2Matched.contains(13)) // "green onions to garnish" must NOT match Step 2

    let step3Matched = CookingWizardView.matchedIngredientIndices(stepIndex: 2, steps: thaiSteps, ingredients: thaiIngredients)
    #expect(step3Matched == Set([10]))

    let step4Matched = CookingWizardView.matchedIngredientIndices(stepIndex: 3, steps: thaiSteps, ingredients: thaiIngredients)
    #expect(step4Matched == Set([11]))
    #expect(!step4Matched.contains(14)) // "peanut sauce" in Step 4 must NOT match "peanuts to garnish"

    let step5Matched = CookingWizardView.matchedIngredientIndices(stepIndex: 4, steps: thaiSteps, ingredients: thaiIngredients)
    #expect(step5Matched == Set([12, 13, 14]))

    // Unclaimed interior gap & collective "the spices" bridging (Sweet Potato & Chorizo Chili)
    let chiliIngredients = [
        "2 large sweet potatoes",
        "1 whole head garlic",
        "2 poblano peppers",
        "2 tablespoons canola oil, divided",
        "1 pound uncooked Mexican chorizo",
        "1 white onion, diced small",
        "1 tablespoon cumin",
        "1 teaspoon smoked paprika",
        "1/4 teaspoon cinnamon",
        "2 cups chicken stock",
        "1 (14.5 ounce) can fire-roasted diced tomatoes",
        "1 chipotle pepper in adobo, from the can",
        "1 (15 ounce) cans black beans, drained and rinsed",
        "1 (15 ounce) can hominy, drained and rinsed"
    ]
    let chiliSteps = [
        "Preheat the oven to 400°F. Line a baking sheet with foil.",
        "Cut the papery top off of the head of garlic to expose the cloves. Place the garlic, sweet potatoes, and poblano peppers on the baking sheet and drizzle with 1 tablespoon oil.",
        "Meanwhile, heat the remaining oil in a large pot over medium-high heat. Remove the chorizo from its casing and cook until browned.",
        "Add the onion to the skillet and saute until translucent. Stir in the spices and cook for 1 minute. Pour in the chicken stock and bring to a boil.",
        "Once the sweet potatoes and peppers are cool enough to handle, use your hands to peel the skins.",
        "Add the tomatoes, chipotle pepper, black beans, and hominy to the pot and simmer."
    ]
    let chiliStep4Matched = CookingWizardView.matchedIngredientIndices(stepIndex: 3, steps: chiliSteps, ingredients: chiliIngredients)
    #expect(chiliStep4Matched == Set([5, 6, 7, 8, 9]))

    // Dutch Oven Beef Stew: parenthetical prep notes ("cut into 2-inch chunks"),
    // derivative product head noun disambiguation ("Beef Broth" != "the beef"),
    // explicit herb addition with "(to garnish)" note ("2 teaspoons Fresh Thyme Leaves (to garnish)"),
    // and sequential prior-step consumption ("Brown the beef", "return the beef to the pot", "until the beef is very tender").
    let stewIngredients = [
        "2 pounds Beef Chuck Roast (cut into 2-inch chunks, excess fat removed)",
        "1 teaspoon Kosher Salt",
        "½ teaspoon Coarsely Ground Black Pepper",
        "2 tablespoons Gluten-free All-Purpose Flour (or Whole Wheat for non-gluten)",
        "2 tablespoons Olive Oil (or avocado oil)",
        "½ Yellow Onion (Chopped Large)",
        "4 Garlic Cloves (minced)",
        "1 Large Carrot (or two small-medium, cut into 2-inch chunks)",
        "2 Yukon Gold Potatoes (diced into 2-inch pieces)",
        "2 Cups Beef Broth (see note)",
        "¼ Cup Tomato Paste",
        "1 tablespoon Worcestershire Sauce",
        "1 Bay Leaves",
        "2 teaspoons Fresh Thyme Leaves (to garnish)"
    ]
    let stewSteps = [
        "Preheat oven to 325° F.",
        "Season the 2 pounds Beef Chuck Roast (cut into chunks) on all sides with 1 teaspoon Kosher Salt and ½ teaspoon Coarsely Ground Black Pepper. Sprinkle the 2 tablespoons Gluten-free All-Purpose Flour over and toss the seasoned beef to coat it on all sides",
        "Heat the 2 tablespoons Olive Oil in a large Dutch oven (8-quart Dutch oven) over medium heat. Brown the beef in batches, on all sides, for 3-4 minutes per batch. Don't worry about cooking the beef all the way through at this stage. Transfer the browned beef to a plate and set aside.",
        "Add the ½ Yellow Onion (chopped), 4 Garlic Cloves (minced), and 1 Large Carrot (chopped) to the pot and cook for 5 minutes.",
        "Add the 2 Yukon Gold Potatoes (chopped), 2 Cups Beef Broth, ¼ Cup Tomato Paste, 1 Bay Leaves, 2 teaspoons Fresh Thyme Leaves, and 1 tablespoon Worcestershire Sauce, and use a wooden spoon to scrape the browned bits from the bottom of the pot.",
        "Bring the mixture to a simmer, stirring, and return the beef to the pot. Cover the Dutch oven, and transfer to the preheated oven",
        "Cook the stew for 2-2.5 hours, or until the beef is very tender. Remove the bay leaf. Taste the stew and season with additional salt and pepper, if necessary. Serve warm."
    ]

    #expect(CookingWizardView.matchedIngredientIndices(stepIndex: 0, steps: stewSteps, ingredients: stewIngredients) == Set([]))
    #expect(CookingWizardView.matchedIngredientIndices(stepIndex: 1, steps: stewSteps, ingredients: stewIngredients) == Set([0, 1, 2, 3]))
    #expect(CookingWizardView.matchedIngredientIndices(stepIndex: 2, steps: stewSteps, ingredients: stewIngredients) == Set([4]))
    #expect(CookingWizardView.matchedIngredientIndices(stepIndex: 3, steps: stewSteps, ingredients: stewIngredients) == Set([5, 6, 7]))
    #expect(CookingWizardView.matchedIngredientIndices(stepIndex: 4, steps: stewSteps, ingredients: stewIngredients) == Set([8, 9, 10, 11, 12, 13]))
    #expect(CookingWizardView.matchedIngredientIndices(stepIndex: 5, steps: stewSteps, ingredients: stewIngredients) == Set([]))
    #expect(CookingWizardView.matchedIngredientIndices(stepIndex: 6, steps: stewSteps, ingredients: stewIngredients) == Set([]))
}

@Test func testExtractFromPlaintextConversationalAndHeaderless() {
    let jalapenoSnippet = """
    Jalapeño Chicken Salad recipe for lunch

    A bright, spicy Jalapeño Chicken Salad makes a quick, flavorful lunch — ready in minutes with cooked chicken, fresh jalapeño, crunchy vegetables, and a creamy dressing.

    Ingredients (shopper-friendly list)
    • 2 cups cooked chicken, shredded or diced
    • 1–2 fresh jalapeños, seeded and finely chopped (adjust to taste)
    • 1/2 cup mayonnaise or Greek yogurt (for a lighter option)
    • 1/4 cup finely chopped celery or cucumber for crunch
    • 2 tablespoons chopped red onion or green onion
    • 1 tablespoon fresh lime juice or lemon juice
    • Salt and black pepper to taste
    • Optional: chopped cilantro, a pinch of cumin, diced avocado, or a drizzle of honey for balance

    Quick method
    1. Combine the cooked chicken, chopped jalapeño, celery (or cucumber), and onion in a bowl.
    2. In a small bowl mix mayonnaise (or yogurt) with lime juice, salt, and pepper. Stir in optional cilantro or spices if using.
    3. Toss dressing with the chicken mixture until evenly coated. Taste and adjust seasoning or jalapeño heat.
    4. Serve immediately on bread, in a wrap, over greens, or refrigerate for up to 3 days.

    Serving ideas
    • Classic sandwich: pile between toasted bread with lettuce and tomato.

    Tips and variations
    • Heat control: leave seeds in the jalapeño for more heat.
    """

    let recipe = RecipeExtractor.extractFromPlaintext(jalapenoSnippet, fallbackTitle: "Jalapeño Chicken Salad")
    #expect(recipe != nil)
    #expect(recipe?.ingredients.count == 8)
    #expect(recipe?.instructions.count == 4)

    let headerlessVideoNotes = """
    Easy Garlic Butter Pasta #tiktokfood #recipes
    • 2 cups cooked spaghetti
    • 3 tbsp unsalted butter
    • 4 cloves garlic, minced
    • Salt and black pepper to taste
    1. Melt the butter in a skillet over medium heat and sauté the garlic for 1 minute.
    2. Toss in the cooked spaghetti with a splash of pasta water and season with salt and pepper.
    """

    let videoRecipe = RecipeExtractor.extractFromPlaintext(headerlessVideoNotes, fallbackTitle: "Garlic Butter Pasta", sourceURL: "https://www.tiktok.com/@chef/video/123")
    #expect(videoRecipe != nil)
    #expect(videoRecipe?.ingredients.count == 4)
    #expect(videoRecipe?.instructions.count == 2)

    // Verify typo-tolerant ("avacados" -> "1-2 diced avocado") and stem-variant ("pickles" -> "1/2 cup pickled veg") matching
    let jalapenoIngs = [
        "2 cups cooked chicken, shredded or diced",
        "1–2 fresh jalapeños, seeded and finely chopped (adjust to taste)",
        "1/2 cup pickled veg, chopped (cucumber and carrots--pickle relish works too)",
        "1/2 cup mayonnaise or Greek yogurt (for a lighter option)",
        "1/4 cup finely chopped celery or cucumber for crunch",
        "3 eggs, yokes removed, chopped.",
        "1/2 tsp onion powder",
        "Salt and black pepper to taste",
        "1 tablespoon fresh lime juice or lemon juice",
        "bunch of cilantro (chopped)",
        "a pinch of cumin",
        "1-2 diced avocado",
        "a drizzle of honey for balance"
    ]
    let jalapenoSteps = [
        "Combine the cooked chicken, chopped jalapeño, pickles (and/or relish), celery (or cucumber), and eggs in a bowl. Stir in optional avacados if using.",
        "In a small bowl mix mayonnaise (or yogurt) with onion powder, salt, and pepper. Stir in optional cilantro, lime juice, honey, or spices if using.",
        "Toss dressing with the chicken mixture until evenly coated. Taste and adjust seasoning or jalapeño heat.",
        "Serve immediately on bread, in a wrap, over greens, or refrigerate for up to 3 days."
    ]
    #expect(CookingWizardView.matchedIngredientIndices(stepIndex: 0, steps: jalapenoSteps, ingredients: jalapenoIngs) == Set([0, 1, 2, 4, 5, 11]))
    #expect(CookingWizardView.matchedIngredientIndices(stepIndex: 1, steps: jalapenoSteps, ingredients: jalapenoIngs) == Set([3, 6, 7, 8, 9, 10, 12]))
}

@Test func testStepIngredientMatchingHandlesRepeatedIngredientsAcrossSections() {
    let ingredients = [
        // Meatballs (0..9)
        "1 pound ground chicken",                                     // 0
        "1 large egg",                                                // 1
        "1/3 cup grated Parmigiano Reggiano",                         // 2
        "1/3 cup Italian breadcrumbs",                                // 3
        "1/2 teaspoon garlic powder",                                 // 4
        "1 teaspoon Italian seasoning",                               // 5
        "1 teaspoon kosher salt",                                     // 6
        "Freshly ground black pepper",                                // 7
        "1/2 teaspoon red pepper flakes",                             // 8
        "2 tablespoons extra virgin olive oil or avocado oil",        // 9
        // FOR THE SOUP (10..19)
        "1 tablespoon extra virgin olive oil or avocado oil",         // 10
        "1 yellow onion, diced",                                      // 11
        "2 large carrots, thinly sliced on the diagonal",             // 12
        "3 garlic cloves, minced",                                    // 13
        "1 teaspoon Italian seasoning",                               // 14
        "3/4 teaspoon kosher salt, plus more to taste",               // 15
        "Freshly ground black pepper",                                // 16
        "8 cups low sodium chicken broth",                            // 17
        "1 cup pearl couscous (or sub a short pasta such as orzo)",   // 18
        "4 cups fresh spinach or kale, chopped"                       // 19
    ]
    let sections: [String?] = Array(repeating: nil, count: 10) + Array(repeating: "For the Soup", count: 10)
    let stepTitles: [String?] = ["Make the meatballs", "Brown the meatballs", "Make the soup", "Serve"]
    let steps = [
        "In a large bowl, add the ground chicken, egg, parmesan, panko, garlic powder, Italian seasoning, salt, black pepper, and red pepper flakes. Mix and form into meatballs.",
        "In a large pot over medium-high heat, warm 1 to 2 tablespoons of olive oil. Brown the meatballs in batches and transfer to a plate.",
        "In the same pot, warm 1 tablespoon olive oil over medium heat. Once oil is hot, add in the onions and carrots and saute until softened. Next, stir in the garlic, Italian seasoning, and salt. Add the broth and pearl couscous and stir. Drop in the meatballs and simmer. Stir in the chopped spinach and cook until wilted.",
        "Serve hot with extra parmesan."
    ]

    let step1 = CookingWizardView.matchedIngredientIndices(
        stepIndex: 0, steps: steps, ingredients: ingredients, stepTitles: stepTitles, ingredientSections: sections
    )
    // Step 1 should claim ONLY the meatball copies (0..8), including parmesan->Parmigiano & panko->breadcrumbs,
    // and NOT consume the soup's Italian seasoning (14), salt (15), or pepper (16).
    #expect(step1.contains(2))   // Parmigiano Reggiano via "parmesan"
    #expect(step1.contains(3))   // breadcrumbs via "panko"
    #expect(step1.contains(5))   // Meatballs Italian seasoning
    #expect(!step1.contains(14)) // Soup Italian seasoning stays unconsumed
    #expect(!step1.contains(15)) // Soup salt stays unconsumed

    let step2 = CookingWizardView.matchedIngredientIndices(
        stepIndex: 1, steps: steps, ingredients: ingredients, stepTitles: stepTitles, ingredientSections: sections
    )
    // Step 2 should claim ONLY the meatballs olive oil (9), leaving the soup's 1 tbsp olive oil (10) unconsumed.
    #expect(step2.contains(9))
    #expect(!step2.contains(10))

    let step3 = CookingWizardView.matchedIngredientIndices(
        stepIndex: 2, steps: steps, ingredients: ingredients, stepTitles: stepTitles, ingredientSections: sections
    )
    // Step 3 must highlight ALL soup ingredients mentioned in the step, including olive oil (10) and Italian seasoning (14)!
    #expect(step3.contains(10)) // 1 tbsp olive oil (FOR THE SOUP)
    #expect(step3.contains(11)) // yellow onion
    #expect(step3.contains(12)) // carrots
    #expect(step3.contains(13)) // garlic cloves
    #expect(step3.contains(14)) // 1 tsp Italian seasoning (FOR THE SOUP)
    #expect(step3.contains(15)) // 3/4 tsp kosher salt (FOR THE SOUP)
    #expect(step3.contains(17)) // chicken broth
    #expect(step3.contains(18)) // pearl couscous
    #expect(step3.contains(19)) // spinach
    #expect(!step3.contains(5)) // Meatballs Italian seasoning not re-highlighted
    #expect(!step3.contains(9)) // Meatballs olive oil not re-highlighted
}

@Test func testRecipeAggregateRatingAndPendingFollowUp() {
    let now = Date()
    let fmt = ISO8601DateFormatter()
    fmt.formatOptions = [.withInternetDateTime]

    let oldUnrated = RecipeCookEntry(
        cookedAt: fmt.string(from: now.addingTimeInterval(-100 * 3600)),
        rating: nil,
        note: "Old unrated"
    )
    let ratedFour = RecipeCookEntry(
        cookedAt: fmt.string(from: now.addingTimeInterval(-48 * 3600)),
        rating: 4,
        note: "Great weeknight meal"
    )
    let ratedFive = RecipeCookEntry(
        cookedAt: fmt.string(from: now.addingTimeInterval(-24 * 3600)),
        rating: 5,
        note: "Added extra garlic"
    )
    let recentUnrated = RecipeCookEntry(
        cookedAt: fmt.string(from: now.addingTimeInterval(-1800)),
        rating: nil,
        note: "Used avocado oil"
    )

    let recipe = RecipeData(
        title: "Italian Wedding Soup",
        ingredients: [],
        instructions: [],
        cookHistory: [oldUnrated, ratedFour, ratedFive, recentUnrated]
    )

    #expect(recipe.ratedCookEntries.count == 2)
    #expect(recipe.averageRating == 4.5)
    #expect(recipe.pendingUnratedRecentCookIndex(referenceDate: now) == 3)

    // Once all recent cooks are rated, no pending follow-up is flagged.
    var allRecentRated = recipe
    allRecentRated.cookHistory[3].rating = 5
    #expect(allRecentRated.pendingUnratedRecentCookIndex(referenceDate: now) == nil)
}

@Test func testRecipeCookHistoryDecodingAndMarkdown() throws {
    let json = """
    {
      "title": "Roasted Carrots",
      "ingredients": [{"text": "1 lb carrots"}],
      "instructions": [{"stepNumber": 1, "text": "Roast at 425F for 25 minutes."}],
      "cookHistory": [
        {
          "cookedAt": "2026-04-12T19:00:00Z",
          "rating": 5,
          "note": "Added honey glaze"
        }
      ]
    }
    """
    let data = Data(json.utf8)
    let recipe = try JSONDecoder().decode(RecipeData.self, from: data)
    #expect(recipe.cookHistory.count == 1)
    #expect(recipe.cookHistory[0].rating == 5)
    #expect(recipe.cookHistory[0].note == "Added honey glaze")
    #expect(recipe.cookHistory[0].formattedStars == "★★★★★")
    #expect(recipe.formattedMarkdown.contains("## Cook Log (1)"))
    #expect(recipe.formattedMarkdown.contains("Added honey glaze"))
}

@Test func testRecipePDFGenerationSingleAndMultiPage() throws {
    let recipe = RecipeData(
        title: "Braised Short Ribs",
        description: "Rich, fork-tender beef short ribs braised in red wine and aromatics.",
        author: "Chef Test",
        sourceURL: "https://example.com/short-ribs",
        yield: "4 servings",
        prepTime: "25 mins",
        cookTime: "2 hrs 30 mins",
        totalTime: "2 hrs 55 mins",
        category: "Dinner",
        cuisine: "French",
        ingredients: [
            RecipeIngredient(text: "4 lbs bone-in beef short ribs", section: "Main"),
            RecipeIngredient(text: "2 tbsp kosher salt", section: "Main"),
            RecipeIngredient(text: "2 cups dry red wine", section: "Braising Liquid"),
            RecipeIngredient(text: "3 cups beef stock", section: "Braising Liquid")
        ],
        instructions: [
            RecipeInstruction(stepNumber: 1, title: "Sear", text: "Brown the seasoned short ribs on all sides in a Dutch oven."),
            RecipeInstruction(stepNumber: 2, title: "Braise", text: "Add red wine and beef stock, cover, and braise at 325°F for 2.5 hours.")
        ],
        nutrition: ["calories": "680 kcal", "protein": "48g"],
        cookHistory: [
            RecipeCookEntry(cookedAt: "2026-11-08T18:30:00Z", rating: 5, note: "Served over creamy polenta.")
        ]
    )

    let pdfData = RecipePDFGenerator.renderPDF(for: recipe)
    #expect(pdfData != nil)
    guard let pdfData else { return }
    // Verify PDF magic header "%PDF-"
    let prefix = String(data: pdfData.prefix(5), encoding: .ascii)
    #expect(prefix == "%PDF-")
    #expect(pdfData.count > 1000)

    let stagedURL = RecipePDFGenerator.stagePDFFile(for: recipe)
    #expect(stagedURL != nil)
    #expect(stagedURL?.lastPathComponent == "braised-short-ribs.pdf")
}

@Test func testExtractFromPlaintextDoesNotMisparseParentheticalCanIngredientsAsSteps() {
    let cookbookOCR = """
    ARKHAN THE CRUEL'S FLAME-ROASTED HALFLING CHILI
    SERVES 4 TO 6
    In a small bowl, mix together the cocoa powder, chili powder, cinnamon, oregano, cumin, allspice, cloves, cayenne, ½ teaspoon salt, and ½ teaspoon pepper. Set aside.
    In a blender or food processor, purée half the kidney beans with about ½ cup of the broth until smooth and set aside.
    INGREDIENTS
    ½ cup unsweetened cocoa powder
    1½ tablespoons chili powder
    1 (15-ounce) can dark red kidney beans, undrained and rinsed
    2 cups low-sodium chicken broth, divided
    4 slices bacon
    1 yellow onion, finely chopped
    5 garlic cloves, finely chopped
    1 (15-ounce) can tomato pureé
    2 tablespoons thick and rich tomato paste
    2 pounds ground turkey (or ground beef, pork, venison)
    1 tablespoon cider vinegar
    """

    let extracted = RecipeExtractor.extractFromPlaintext(cookbookOCR, fallbackTitle: "Arkhan Chili")
    #expect(extracted == nil)
}

@Test func testFractionFormatterSpelledOutAndASCIIAndOCRGlitches() {
    #expect(FractionFormatter.format("One and one-quarter teaspoons ground cinnamon") == "1 ¼ teaspoons ground cinnamon")
    #expect(FractionFormatter.format("two and a half cups chicken broth") == "2 ½ cups chicken broth")
    #expect(FractionFormatter.format("three-quarters teaspoon ground allspice") == "¾ teaspoon ground allspice")
    #expect(FractionFormatter.format("1 1/4 cups flour") == "1 ¼ cups flour")
    #expect(FractionFormatter.format("3/4 tsp salt") == "¾ tsp salt")
    #expect(FractionFormatter.format("1/% tablespoons chili powder") == "1 ½ tablespoons chili powder")
    #expect(FractionFormatter.format("V2 teaspoon salt") == "½ teaspoon salt")
}

@Test func testVerificationWizardSuspiciousInstructionDetection() {
    #expect(IngredientVerificationWizardView.detectSuspiciousInstructionLine("Stir in 1/% teaspoon salt and simmer."))
    #expect(IngredientVerificationWizardView.detectSuspiciousInstructionLine("Add 1/2 cup broth and bring to a boil."))
    #expect(IngredientVerificationWizardView.detectSuspiciousInstructionLine("Mix in one-quarter cup brown sugar."))
    #expect(!IngredientVerificationWizardView.detectSuspiciousInstructionLine("Add the ground turkey and break it into large chunks, then stir to mix."))
}

@Test func testExtractFromPlaintextPreservesStepTitlesFromVerifiedNotes() {
    let verifiedNotes = """
    A hearty chili rich with spices.
    Prep Time: 15 minutes
    Cook Time: 30 minutes
    Servings: 4 to 6 servings

    Ingredients:
    - 1 ½ tablespoons unsweetened cocoa powder
    - 1 ½ tablespoons chili powder
    - 2 cups low-sodium chicken broth

    Instructions:
    1. Prepare the spice mixture: In a small bowl, mix together the cocoa powder and chili powder.
    2. Simmer the chili: Adjust the heat to medium-low and simmer for 30 minutes.
    """

    let extracted = RecipeExtractor.extractFromPlaintext(verifiedNotes, fallbackTitle: "Halfling Chili")
    #expect(extracted != nil)
    #expect(extracted?.instructions.count == 2)
    #expect(extracted?.instructions[0].title == "Prepare the spice mixture")
    #expect(extracted?.instructions[0].text == "In a small bowl, mix together the cocoa powder and chili powder.")
    #expect(extracted?.instructions[1].title == "Simmer the chili")
    #expect(extracted?.instructions[1].text == "Adjust the heat to medium-low and simmer for 30 minutes.")
}

@Test func testVerificationWizardReorderItems() {
    var items = ["first", "second", "third", "fourth"]
    IngredientVerificationWizardView.reorderItems(&items, from: 0, to: 2)
    #expect(items == ["second", "third", "first", "fourth"])

    IngredientVerificationWizardView.reorderItems(&items, from: 3, to: 1)
    #expect(items == ["second", "fourth", "third", "first"])

    // Out-of-bounds or no-op moves leave the array unchanged
    IngredientVerificationWizardView.reorderItems(&items, from: 1, to: 1)
    #expect(items == ["second", "fourth", "third", "first"])
    IngredientVerificationWizardView.reorderItems(&items, from: -1, to: 2)
    #expect(items == ["second", "fourth", "third", "first"])
}

@Test func testVerificationWizardMergeRows() {
    var ings = [
        IngredientVerificationWizardView.EditableIngredient(text: "3 cups whole-wheat bread flour plus", section: nil, isConfirmed: false, hasOCRSuspicion: false),
        IngredientVerificationWizardView.EditableIngredient(text: "extra for dusting and sprinkling", section: nil, isConfirmed: false, hasOCRSuspicion: true),
        IngredientVerificationWizardView.EditableIngredient(text: "(optional)", section: nil, isConfirmed: false, hasOCRSuspicion: true),
        IngredientVerificationWizardView.EditableIngredient(text: "1/4 cup butter, diced", section: nil, isConfirmed: false, hasOCRSuspicion: true)
    ]
    IngredientVerificationWizardView.mergeIngredientRow(&ings, at: 1)
    #expect(ings.count == 3)
    #expect(ings[0].text == "3 cups whole-wheat bread flour plus extra for dusting and sprinkling")

    IngredientVerificationWizardView.mergeIngredientRow(&ings, at: 1)
    #expect(ings.count == 2)
    #expect(ings[0].text == "3 cups whole-wheat bread flour plus extra for dusting and sprinkling (optional)")
    #expect(!ings[0].hasOCRSuspicion)

    var steps = [
        IngredientVerificationWizardView.EditableInstruction(title: "", text: "Put the flour in a mixing bowl or a food", section: nil, isConfirmed: false, hasOCRSuspicion: false),
        IngredientVerificationWizardView.EditableInstruction(title: "", text: "processor. Add 1/2 cup butter.", section: nil, isConfirmed: false, hasOCRSuspicion: true)
    ]
    IngredientVerificationWizardView.mergeInstructionRow(&steps, at: 1)
    #expect(steps.count == 1)
    #expect(steps[0].text == "Put the flour in a mixing bowl or a food processor. Add ½ cup butter.")
    #expect(!steps[0].hasOCRSuspicion)
}

@Test func testExtractFromPlaintextJoinsMultilineCookbookIngredientsAndSteps() {
    let sconesOCR = """
    WHOLE-WHEAT MOLASSES SCONES
    Serve these scones warm or cold, split, and topped with crème fraîche
    or thick cream and "Dumbledor" Blueberry and Honey Jelly (page 117)
    or Spiced Plum Jelly (page 120). They are best eaten on the day they
    are made.
    MAKES FOURTEEN
    PREP AND COOK 30 MINUTES
    INGREDIENTS
    3 cups whole-wheat bread flour plus
    extra for dusting and sprinkling
    (optional)
    ¼ cup butter, diced
    About ¼ cup light brown sugar
    3 teaspoons baking powder
    ½ cup plain yogurt
    2 tablespoons blackstrap molasses
    1 egg, beaten
    1 Put the flour in a mixing bowl or a food
    processor. Add the butter and rub in with
    your fingertips or process until the mixture
    resembles fine bread crumbs. Stir in the sugar
    and baking powder.
    2 Stir the baking soda into the yogurt, then
    add to the flour mixture with the blackstrap
    molasses. Gradually mix in enough of the
    beaten egg to form a soft but not sticky
    dough.
    3 Knead lightly, then roll out on a lightly
    floured surface until ¾-inch thick. Working
    quickly, cut out 2-inch circles using a plain
    cookie cutter. Transfer to a greased baking
    sheet. Re-knead the trimmings and continue
    rolling and stamping out until all the mixture
    has been used.
    4 Add to the baking sheet and sprinkle the
    tops with a little extra flour or leave plain,
    if desired. Bake in a preheated oven, 425°F,
    for 6 to 8 minutes until well risen and
    browned.
    """

    let extracted = RecipeExtractor.extractFromPlaintext(sconesOCR, fallbackTitle: "WHOLE-WHEAT MOLASSES SCONES")
    #expect(extracted != nil)
    guard let extracted else { return }

    #expect(extracted.ingredients.count == 7)
    #expect(extracted.ingredients[0].text == "3 cups whole-wheat bread flour plus extra for dusting and sprinkling (optional)")
    #expect(extracted.ingredients[1].text == "¼ cup butter, diced")
    #expect(extracted.ingredients[2].text == "About ¼ cup light brown sugar")
    #expect(extracted.ingredients[3].text == "3 teaspoons baking powder")
    #expect(extracted.ingredients[4].text == "½ cup plain yogurt")
    #expect(extracted.ingredients[5].text == "2 tablespoons blackstrap molasses")
    #expect(extracted.ingredients[6].text == "1 egg, beaten")

    #expect(extracted.instructions.count == 4)
    #expect(extracted.instructions[0].stepNumber == 1)
    #expect(extracted.instructions[0].text == "Put the flour in a mixing bowl or a food processor. Add the butter and rub in with your fingertips or process until the mixture resembles fine bread crumbs. Stir in the sugar and baking powder.")
    #expect(extracted.instructions[1].stepNumber == 2)
    #expect(extracted.instructions[1].text == "Stir the baking soda into the yogurt, then add to the flour mixture with the blackstrap molasses. Gradually mix in enough of the beaten egg to form a soft but not sticky dough.")
    #expect(extracted.instructions[2].stepNumber == 3)
    #expect(extracted.instructions[2].text.hasPrefix("Knead lightly, then roll out on a lightly floured surface"))
    #expect(extracted.instructions[2].text.hasSuffix("until all the mixture has been used."))
    #expect(extracted.instructions[3].stepNumber == 4)
    #expect(extracted.instructions[3].text.hasPrefix("Add to the baking sheet and sprinkle"))
    #expect(extracted.instructions[3].text.hasSuffix("until well risen and browned."))
}

@Test func testJSONLDBackfillsWPRMIngredientSections() {
    let html = """
    <html>
    <head>
      <script type="application/ld+json">
      {
        "@context": "https://schema.org",
        "@type": "Recipe",
        "name": "Pork Medallions with Mushroom Gravy",
        "recipeIngredient": [
          "1 pork tenderloin (1 to 1 1/2 pounds)",
          "3 tablespoons flour",
          "1 teaspoon salt",
          "1/2 tsp EACH garlic powder, onion powder, pepper, paprika",
          "12 ounces baby bella mushrooms",
          "1 shallot, minced",
          "2 1/2 cups reduced sodium beef broth"
        ],
        "recipeInstructions": [
          {"@type": "HowToStep", "text": "Season and sear the pork medallions."},
          {"@type": "HowToStep", "text": "Make the mushroom gravy in the same skillet."}
        ]
      }
      </script>
    </head>
    <body>
      <div class="wprm-recipe-ingredients-container">
        <div class="wprm-recipe-ingredient-group">
          <h4 class="wprm-recipe-group-name wprm-recipe-ingredient-group-name">PORK</h4>
          <ul class="wprm-recipe-ingredients">
            <li class="wprm-recipe-ingredient"><div class="wprm-checkbox"></div><span class="wprm-recipe-ingredient-amount">1</span> <span class="wprm-recipe-ingredient-name">pork tenderloin (1 to 1½ pounds)</span></li>
            <li class="wprm-recipe-ingredient"><span>3 tablespoons</span> flour</li>
            <li class="wprm-recipe-ingredient">1 teaspoon <a href="#">salt</a></li>
            <li class="wprm-recipe-ingredient">1/2 tsp EACH garlic powder, onion powder, pepper, paprika</li>
          </ul>
        </div>
        <div class="wprm-recipe-ingredient-group">
          <h4 class="wprm-recipe-group-name wprm-recipe-ingredient-group-name">MUSHROOM GRAVY</h4>
          <ul class="wprm-recipe-ingredients">
            <li class="wprm-recipe-ingredient">12 ounces baby bella mushrooms</li>
            <li class="wprm-recipe-ingredient">1 shallot, minced</li>
            <li class="wprm-recipe-ingredient">2 ½ cups reduced sodium beef broth</li>
          </ul>
        </div>
      </div>
      <div class="wprm-recipe-instructions-container">
        <div class="wprm-recipe-instruction-group">
          <h4 class="wprm-recipe-group-name">COOKING</h4>
          <ul><li>Sear pork.</li></ul>
        </div>
      </div>
    </body>
    </html>
    """

    let recipe = RecipeExtractor.extract(html: html, sourceURL: "https://carlsbadcravings.com/pork-medallions")
    #expect(recipe != nil)
    guard let recipe else { return }

    #expect(recipe.ingredients.count == 7)
    #expect(recipe.ingredients[0].section == "PORK")
    #expect(recipe.ingredients[1].section == "PORK")
    #expect(recipe.ingredients[2].section == "PORK")
    #expect(recipe.ingredients[3].section == "PORK")
    #expect(recipe.ingredients[4].section == "MUSHROOM GRAVY")
    #expect(recipe.ingredients[5].section == "MUSHROOM GRAVY")
    #expect(recipe.ingredients[6].section == "MUSHROOM GRAVY")
}

@Test func testJSONLDBackfillsTastyRecipesIngredientSections() {
    let html = """
    <html>
    <head>
      <script type="application/ld+json">
      {
        "@context": "https://schema.org",
        "@type": "Recipe",
        "name": "Thai Peanut Noodles",
        "recipeIngredient": [
          "8 oz rice noodles",
          "2 cups shredded cabbage",
          "1/2 cup creamy peanut butter",
          "2 tbsp soy sauce"
        ],
        "recipeInstructions": ["Boil noodles and toss with sauce."]
      }
      </script>
    </head>
    <body>
      <div class="tasty-recipes-ingredients">
        <h3>Ingredients</h3>
        <div class="tasty-recipes-ingredients-body">
          <h4>For the Noodles:</h4>
          <ul>
            <li>8 oz rice noodles</li>
            <li>2 cups shredded cabbage</li>
          </ul>
          <p><strong>Peanut Sauce</strong></p>
          <ul>
            <li>1/2 cup creamy peanut butter</li>
            <li>2 tbsp soy sauce</li>
          </ul>
        </div>
      </div>
    </body>
    </html>
    """

    let recipe = RecipeExtractor.extract(html: html)
    #expect(recipe != nil)
    guard let recipe else { return }

    #expect(recipe.ingredients.count == 4)
    #expect(recipe.ingredients[0].section == "For the Noodles")
    #expect(recipe.ingredients[1].section == "For the Noodles")
    #expect(recipe.ingredients[2].section == "Peanut Sauce")
    #expect(recipe.ingredients[3].section == "Peanut Sauce")
}

@Test func testJSONLDBackfillsMediavineCreateAndHandlesCountMismatch() {
    let html = """
    <html>
    <head>
      <script type="application/ld+json">
      {
        "@context": "https://schema.org",
        "@type": "Recipe",
        "name": "Garlic Herb Chicken",
        "recipeIngredient": [
          "2 lbs chicken thighs",
          "1 tsp kosher salt",
          "2 tbsp olive oil",
          "1 cup chicken broth",
          "1/2 cup heavy cream"
        ],
        "recipeInstructions": ["Sear chicken, then simmer in cream sauce."]
      }
      </script>
    </head>
    <body>
      <div class="mv-create-ingredients">
        <h3>Ingredients</h3>
        <h4>Chicken</h4>
        <ul>
          <li>2 lbs chicken thighs</li>
          <li>1 tsp kosher salt</li>
        </ul>
        <h4>Cream Sauce</h4>
        <ul>
          <li>1 cup chicken broth</li>
          <li>1/2 cup heavy cream</li>
        </ul>
      </div>
    </body>
    </html>
    """

    let recipe = RecipeExtractor.extract(html: html)
    #expect(recipe != nil)
    guard let recipe else { return }

    #expect(recipe.ingredients.count == 5)
    #expect(recipe.ingredients[0].section == "Chicken")
    #expect(recipe.ingredients[1].section == "Chicken")
    #expect(recipe.ingredients[2].section == nil)
    #expect(recipe.ingredients[3].section == "Cream Sauce")
    #expect(recipe.ingredients[4].section == "Cream Sauce")
}

@Test func testJSONLDDoesNotBackfillFromUnrelatedDOMRecipe() {
    let html = """
    <html>
    <head>
      <script type="application/ld+json">
      {
        "@context": "https://schema.org",
        "@type": "Recipe",
        "name": "Chocolate Cake",
        "recipeIngredient": [
          "2 cups all-purpose flour",
          "1 cup cocoa powder",
          "2 cups granulated sugar"
        ],
        "recipeInstructions": ["Mix and bake."]
      }
      </script>
    </head>
    <body>
      <div class="wprm-recipe-ingredient-group">
        <h4 class="wprm-recipe-group-name">SALSA</h4>
        <ul>
          <li class="wprm-recipe-ingredient">4 roma tomatoes</li>
          <li class="wprm-recipe-ingredient">1 jalapeno pepper</li>
          <li class="wprm-recipe-ingredient">1/2 red onion</li>
        </ul>
      </div>
    </body>
    </html>
    """

    let recipe = RecipeExtractor.extract(html: html)
    #expect(recipe != nil)
    guard let recipe else { return }

    #expect(recipe.ingredients.allSatisfy { $0.section == nil })
}

@Test func testJSONLDBackfillsCustomDOMIngredientSections() {
    let html = """
    <html><head><script type="application/ld+json">{
        "@context": "https://schema.org",
        "@type": "Recipe",
        "name": "Trout Amandine",
        "recipeIngredient": [
            "16 oz baby potatoes, halved",
            "16 oz fresh green beans, trimmed",
            "20 oz trout fillets (about 2 fillets)",
            "1/2 cup sliced almonds (2 oz)",
            "2 lemon, halved",
            "4 tbsp olive oil",
            "4 tbsp butter",
            "Salt and black pepper to taste"
        ],
        "recipeInstructions": ["Roast vegetables and pan-sear trout."]
    }</script></head><body>
        <section>
            <span>INGREDIENTS</span>
            <h2>Gather as you go</h2>
            <div class="grid">
                <div>
                    <h3>For the Roasted Vegetables</h3>
                    <label><input type="checkbox"/><span>16 oz baby potatoes, halved</span></label>
                    <label><input type="checkbox"/><span>16 oz fresh green beans, trimmed</span></label>
                </div>
                <div>
                    <h3>For the Trout</h3>
                    <label><input type="checkbox"/><span>20 oz trout fillets (about 2 fillets)</span></label>
                </div>
                <div>
                    <h3>For the Amandine Sauce</h3>
                    <label><input type="checkbox"/><span>½ cup sliced almonds (2 oz)</span></label>
                    <label><input type="checkbox"/><span>2 lemon, halved</span></label>
                </div>
                <div>
                    <h3>From Your Pantry</h3>
                    <label><input type="checkbox"/><span>4 tbsp olive oil</span></label>
                    <label><input type="checkbox"/><span>4 tbsp butter</span></label>
                    <label><input type="checkbox"/><span>Salt and black pepper to taste</span></label>
                </div>
            </div>
        </section>
    </body></html>
    """

    let recipe = RecipeExtractor.extract(html: html, sourceURL: "https://example.com/trout")
    #expect(recipe != nil)
    guard let recipe else { return }
    #expect(recipe.ingredients.map(\.section) == [
        "For the Roasted Vegetables",
        "For the Roasted Vegetables",
        "For the Trout",
        "For the Amandine Sauce",
        "For the Amandine Sauce",
        "From Your Pantry",
        "From Your Pantry",
        "From Your Pantry"
    ])
}

@Test func testVerificationWizardSectionHelpers() {
    var rows = [
        IngredientVerificationWizardView.EditableIngredient(text: "1 pork tenderloin", section: nil, isConfirmed: false, hasOCRSuspicion: false),
        IngredientVerificationWizardView.EditableIngredient(text: "3 tbsp flour", section: nil, isConfirmed: false, hasOCRSuspicion: false),
        IngredientVerificationWizardView.EditableIngredient(text: "12 oz mushrooms", section: nil, isConfirmed: false, hasOCRSuspicion: false),
        IngredientVerificationWizardView.EditableIngredient(text: "1 shallot", section: nil, isConfirmed: false, hasOCRSuspicion: false)
    ]

    // Inserting a divider at row 0 applies to all contiguous ungrouped rows below it.
    IngredientVerificationWizardView.insertSectionHeader(&rows, at: 0, title: "PORK")
    #expect(rows.map(\.section) == ["PORK", "PORK", "PORK", "PORK"])

    // Inserting a divider at row 2 splits the section cleanly without affecting rows above.
    IngredientVerificationWizardView.insertSectionHeader(&rows, at: 2, title: "MUSHROOM GRAVY")
    #expect(rows.map(\.section) == ["PORK", "PORK", "MUSHROOM GRAVY", "MUSHROOM GRAVY"])
    #expect(IngredientVerificationWizardView.contiguousSectionCount(in: rows, startingAt: 0) == 2)
    #expect(IngredientVerificationWizardView.contiguousSectionCount(in: rows, startingAt: 2) == 2)
    #expect(IngredientVerificationWizardView.sectionStartIndex(in: rows, for: 3) == 2)

    // Inserting a divider in the middle of PORK only affects PORK rows, leaving MUSHROOM GRAVY intact.
    IngredientVerificationWizardView.insertSectionHeader(&rows, at: 1, title: "COATING")
    #expect(rows.map(\.section) == ["PORK", "COATING", "MUSHROOM GRAVY", "MUSHROOM GRAVY"])

    // Removing a divider merges its rows back into the section above.
    IngredientVerificationWizardView.removeSectionHeader(&rows, at: 1)
    #expect(rows.map(\.section) == ["PORK", "PORK", "MUSHROOM GRAVY", "MUSHROOM GRAVY"])

    // Renaming updates only the contiguous section.
    IngredientVerificationWizardView.renameContiguousSection(&rows, startingAt: 0, to: "Pork Seasoning")
    #expect(rows.map(\.section) == ["Pork Seasoning", "Pork Seasoning", "MUSHROOM GRAVY", "MUSHROOM GRAVY"])

    // Dragging/reordering an ingredient across a section boundary adopts the destination section.
    IngredientVerificationWizardView.reorderIngredient(&rows, from: 0, to: 3)
    #expect(rows.map(\.text) == ["3 tbsp flour", "12 oz mushrooms", "1 shallot", "1 pork tenderloin"])
    #expect(rows.map(\.section) == ["Pork Seasoning", "MUSHROOM GRAVY", "MUSHROOM GRAVY", "MUSHROOM GRAVY"])

    // Removing the first section header clears its rows to nil without affecting later sections.
    IngredientVerificationWizardView.removeSectionHeader(&rows, at: 0)
    #expect(rows.map(\.section) == [nil, "MUSHROOM GRAVY", "MUSHROOM GRAVY", "MUSHROOM GRAVY"])
}

@Test func testExtractFromPlaintextCapturesColumnarAndStackedServingsAndTimes() {
    let columnarText = """
    Garlic Butter Shrimp
    SERVINGS : 4 SERVINGS
    - - - - - - - - - - - - - - - - - - - -
    PREP TIME        COOK TIME       TOTAL TIME
    5 MINS           10 MINS         15 MINS
    - - - - - - - - - - - - - - - - - - - -

    Ingredients:
    - 1 lb shrimp, peeled and deveined
    - 3 tbsp butter
    - 4 cloves garlic, minced

    Instructions:
    1. Melt butter in a skillet over medium-high heat.
    2. Add garlic and shrimp and cook until pink, about 3 minutes per side.
    """

    let columnar = RecipeExtractor.extractFromPlaintext(columnarText)
    #expect(columnar != nil)
    #expect(columnar?.yield == "4 servings")
    #expect(columnar?.prepTime == "5 mins")
    #expect(columnar?.cookTime == "10 mins")
    #expect(columnar?.totalTime == "15 mins")

    let stackedText = """
    Garlic Butter Shrimp
    SERVINGS
    4 SERVINGS
    PREP TIME
    5 MINS
    COOK TIME
    10 MINS
    TOTAL TIME
    15 MINS

    Ingredients:
    - 1 lb shrimp
    - 3 tbsp butter

    Instructions:
    1. Cook shrimp in butter until pink.
    """

    let stacked = RecipeExtractor.extractFromPlaintext(stackedText)
    #expect(stacked != nil)
    #expect(stacked?.yield == "4 servings")
    #expect(stacked?.prepTime == "5 mins")
    #expect(stacked?.cookTime == "10 mins")
    #expect(stacked?.totalTime == "15 mins")
}

@Test func testHTMLBackfillsMissingServingsAndTimesFromVisibleCard() {
    let html = """
    <html>
    <head>
      <script type="application/ld+json">
      {
        "@context": "https://schema.org",
        "@type": "Recipe",
        "name": "Quick Garlic Shrimp",
        "recipeIngredient": ["1 lb shrimp", "3 tbsp butter"],
        "recipeInstructions": [{"@type": "HowToStep", "text": "Cook shrimp in butter."}]
      }
      </script>
    </head>
    <body>
      <div class="recipe-card-header">
        <div class="servings">SERVINGS : 4 SERVINGS</div>
        <div class="times">
          <div><span>PREP TIME</span><span>5 MINS</span></div>
          <div><span>COOK TIME</span><span>10 MINS</span></div>
          <div><span>TOTAL TIME</span><span>15 MINS</span></div>
        </div>
      </div>
    </body>
    </html>
    """

    let recipe = RecipeExtractor.extract(html: html)
    #expect(recipe != nil)
    #expect(recipe?.yield == "4 servings")
    #expect(recipe?.prepTime == "5 mins")
    #expect(recipe?.cookTime == "10 mins")
    #expect(recipe?.totalTime == "15 mins")
}

@Test func testRecipeScalerScalesServingsIngredientsAndInstructionsSafely() {
    #expect(RecipeScaler.parseBaseServings(from: "4 servings") == 4.0)
    #expect(RecipeScaler.parseBaseServings(from: "4 to 6 servings") == 4.0)
    #expect(RecipeScaler.parseBaseServings(from: "Makes 12 cookies") == 12.0)
    #expect(RecipeScaler.scaleYield("4 servings", factor: 1.5) == "6 servings")
    #expect(RecipeScaler.scaleYield("4 to 6 servings", factor: 2.0) == "8 to 12 servings")

    // Ingredients: fractions, ranges, package sizes vs equivalent weights, unit plurality
    #expect(RecipeScaler.scaleIngredient("½ cup flour", factor: 2.0) == "1 cup flour")
    #expect(RecipeScaler.scaleIngredient("1 cup flour", factor: 2.0) == "2 cups flour")
    #expect(RecipeScaler.scaleIngredient("2 cups broth", factor: 0.5) == "1 cup broth")
    #expect(RecipeScaler.scaleIngredient("1 1/2 tbsp butter", factor: 2.0) == "3 tbsp butter")
    #expect(RecipeScaler.scaleIngredient("1-2 tsp chili powder", factor: 2.0) == "2-4 tsp chili powder")
    #expect(RecipeScaler.scaleIngredient("2 (15-ounce) cans black beans", factor: 2.0) == "4 (15-ounce) cans black beans")
    #expect(RecipeScaler.scaleIngredient("1/2 lb (225 g) ground pork", factor: 2.0) == "1 lb (450 g) ground pork")

    // Instructions: scale culinary measurements, preserve temps, timers, dimensions, and package sizes
    let step = "Preheat oven to 350°F. Grease a 9x13-inch pan with 1 tablespoon butter. Whisk 1/2 cup broth, 2 tbsp soy sauce, and 1 (15-ounce) can diced tomatoes, then bake for 25 minutes until golden."
    let scaledStep = RecipeScaler.scaleInstruction(step, factor: 2.0)
    #expect(scaledStep.contains("350°F"))
    #expect(scaledStep.contains("9x13-inch"))
    #expect(scaledStep.contains("2 tablespoons butter"))
    #expect(scaledStep.contains("1 cup broth"))
    #expect(scaledStep.contains("4 tbsp soy sauce"))
    #expect(scaledStep.contains("2 (15-ounce) cans diced tomatoes") || scaledStep.contains("(15-ounce) can"))
    #expect(scaledStep.contains("25 minutes"))

    // Full recipe scaling preserves prep/cook/total times
    let recipe = RecipeData(
        title: "Garlic Shrimp",
        yield: "4 servings",
        prepTime: "5 mins",
        cookTime: "10 mins",
        totalTime: "15 mins",
        ingredients: [
            RecipeIngredient(text: "1 lb shrimp"),
            RecipeIngredient(text: "2 tablespoons butter"),
            RecipeIngredient(text: "½ cup white wine")
        ],
        instructions: [
            RecipeInstruction(stepNumber: 1, text: "Melt 2 tablespoons butter in a 10-inch skillet over medium heat."),
            RecipeInstruction(stepNumber: 2, text: "Add shrimp and ½ cup white wine; cook for 5 minutes.")
        ]
    )
    let scaled = RecipeScaler.scale(recipe: recipe, factor: 1.5)
    #expect(scaled.yield == "6 servings")
    #expect(scaled.prepTime == "5 mins")
    #expect(scaled.cookTime == "10 mins")
    #expect(scaled.totalTime == "15 mins")
    #expect(scaled.ingredients[0].text == "1½ lb shrimp")
    #expect(scaled.ingredients[1].text == "3 tablespoons butter")
    #expect(scaled.ingredients[2].text == "¾ cup white wine")
    #expect(scaled.instructions[0].text == "Melt 3 tablespoons butter in a 10-inch skillet over medium heat.")
    #expect(scaled.instructions[1].text == "Add shrimp and ¾ cup white wine; cook for 5 minutes.")
}







