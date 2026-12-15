import Foundation
import PDFKit
import CryptoKit

/// Pearson Edexcel IAL, first teaching 2018. These are curated browsing tags, not
/// model-generated syllabuses. References identify the source section; some broad
/// specification sections are split into smaller tags for useful question selection.
enum SpecificationTopics {
    private static let mathsURL = ModuleTopicCatalog.mechanics2.syllabusURL
    private static let physicsURL = "https://qualifications.pearson.com/content/dam/pdf/International%20Advanced%20Level/Physics/2018/Specification%20and%20Sample%20Assessment/9781446957783_IAL_Physics_Iss3.pdf"
    private static let chemistryURL = "https://qualifications.pearson.com/content/dam/pdf/International%20Advanced%20Level/Chemistry/2018/Specification-and-Sample-Assessment/International-A-Level-Chemistry-Spec.pdf"

    private static func topic(_ id: String, _ name: String, _ reference: String,
                              _ scope: String, _ keywords: [String]) -> QuestionTopic {
        QuestionTopic(id: id, name: name, keywords: keywords, scope: scope, specificationReference: reference)
    }

    private static func maths(_ code: String, _ name: String, _ topics: [QuestionTopic]) -> ModuleTopicCatalog {
        ModuleTopicCatalog(code: code, name: name, syllabusURL: mathsURL, topics: topics,
            specification: "Pearson Edexcel IAL · 2018 specification · Mathematics issue 3")
    }

    private static func physics(_ code: String, _ name: String, _ topics: [QuestionTopic]) -> ModuleTopicCatalog {
        ModuleTopicCatalog(code: code, name: name, syllabusURL: physicsURL, topics: topics,
            specification: "Pearson Edexcel IAL · 2018 specification · Physics issue 3")
    }

    private static func chemistry(_ code: String, _ name: String, _ topics: [QuestionTopic]) -> ModuleTopicCatalog {
        ModuleTopicCatalog(code: code, name: name, syllabusURL: chemistryURL, topics: topics,
            specification: "Pearson Edexcel IAL · 2018 specification · Chemistry issue 1")
    }

    static let fp1 = maths("WFM01", "Further Pure Mathematics 1", [
        topic("complex-numbers", "Complex numbers", "FP1 §1", "Cartesian complex arithmetic, conjugates and Argand diagrams.", ["complex", "conjugate", "Argand"]),
        topic("quadratic-roots", "Roots of quadratics", "FP1 §2", "Relations between roots and coefficients; equations with transformed roots.", ["sum of roots", "product of roots", "new roots"]),
        topic("numerical-roots", "Numerical root finding", "FP1 §3", "Bisection, interpolation and Newton–Raphson approximations.", ["bisection", "interpolation", "Newton Raphson"]),
        topic("conics", "Parabolas and rectangular hyperbolas", "FP1 §4", "Cartesian and parametric forms, focus/directrix, tangents and normals.", ["parabola", "rectangular hyperbola", "directrix", "focus"]),
        topic("matrices", "Matrix algebra", "FP1 §5", "Matrix operations, 2×2 determinants and inverses.", ["matrix", "matrices", "determinant", "inverse"]),
        topic("matrix-transformations", "Matrix transformations", "FP1 §6", "Plane transformations and composition using matrices.", ["transformation", "rotation", "reflection", "enlargement"]),
        topic("series", "Finite series", "FP1 §7", "Summation involving powers of positive integers.", ["summation", "sum to", "series"]),
        topic("induction", "Proof by induction", "FP1 §8", "Inductive proofs, including sums, divisibility, sequences and matrices.", ["induction", "divisible", "prove"])
    ])

    static let fp2 = maths("WFM02", "Further Pure Mathematics 2", [
        topic("inequalities", "Inequalities and modulus", "FP2 §1", "Algebraic and rational inequalities, including absolute values.", ["inequality", "inequalities", "modulus"]),
        topic("difference-series", "Series by differences", "FP2 §2", "Telescoping sums, often after partial fractions.", ["method of differences", "partial fractions", "summation"]),
        topic("complex-numbers", "Further complex numbers", "FP2 §3", "Exponential/polar forms, de Moivre, roots and complex loci.", ["de Moivre", "argument", "complex roots", "locus"]),
        topic("first-order-odes", "First-order differential equations", "FP2 §4", "First-order equations, integrating factors and substitutions.", ["integrating factor", "first order", "differential equation"]),
        topic("second-order-odes", "Second-order differential equations", "FP2 §5", "Linear second-order equations, complementary functions and particular integrals.", ["second order", "complementary function", "particular integral"]),
        topic("taylor-series", "Maclaurin and Taylor expansions", "FP2 §6", "Function expansions and series solutions of differential equations.", ["Maclaurin", "Taylor", "expansion"]),
        topic("polar-coordinates", "Polar curves and areas", "FP2 §7", "Polar graphs, tangents and areas by integration.", ["polar", "initial line", "radius vector"])
    ])

    static let fp3 = maths("WFM03", "Further Pure Mathematics 3", [
        topic("hyperbolic-functions", "Hyperbolic functions", "FP3 §1", "Hyperbolic identities, graphs and inverse hyperbolic functions.", ["hyperbolic", "sinh", "cosh", "tanh"]),
        topic("conics", "Ellipses and hyperbolas", "FP3 §2", "Conic equations, eccentricity, foci, directrices and parametric geometry.", ["ellipse", "hyperbola", "eccentricity", "directrix"]),
        topic("differentiation", "Further differentiation", "FP3 §3", "Additional derivatives and differentiation of inverse functions.", ["differentiate", "derivative", "inverse function"]),
        topic("integration", "Further integration", "FP3 §4", "Further integration techniques and applications, including lengths and surfaces.", ["integrate", "integration", "arc length", "surface area"]),
        topic("vectors", "Three-dimensional vectors", "FP3 §5", "Vector geometry of lines and planes, products, angles and distances.", ["vector", "plane", "scalar product", "cross product"]),
        topic("matrices", "Further matrix algebra", "FP3 §6", "3×3 matrices, linear systems, eigenvalues, eigenvectors and diagonalisation.", ["eigenvalue", "eigenvector", "diagonal", "matrix", "determinant"])
    ])

    static let mechanics2: ModuleTopicCatalog = {
        var catalog = ModuleTopicCatalog.mechanics2 // Retain the existing saved topic IDs.
        catalog.specification = "Pearson Edexcel IAL · 2018 specification · Mathematics issue 3"
        let scopes = [
            "Projectile motion and variable motion expressed using calculus or vectors.",
            "Mass centres of composite bodies, laminas, wires and equilibrium of suspended bodies.",
            "Work, kinetic/potential energy, conservation and power.",
            "Impulse, momentum and restitution in direct impacts.",
            "Rigid-body equilibrium, moments, friction, ladders and tipping."
        ]
        for index in catalog.topics.indices {
            catalog.topics[index].scope = scopes[index]
            catalog.topics[index].specificationReference = "M2 §\(index + 1)"
        }
        return catalog
    }()

    private static let physics4Topics = [
        topic("momentum", "Impulse and collisions", "U4 §4.3", "Impulse and momentum conservation, including two-dimensional collisions.", ["impulse", "momentum", "collision"]),
        topic("circular-motion", "Circular motion", "U4 §4.3", "Angular motion and centripetal acceleration/force.", ["centripetal", "angular velocity", "circular"]),
        topic("electric-fields", "Electric fields and potential", "U4 §4.4", "Uniform/radial fields, Coulomb forces, field lines and electric potential.", ["Coulomb", "electric field", "equipotential"]),
        topic("capacitors", "Capacitors and RC circuits", "U4 §4.4", "Stored charge/energy, charging, discharge and time constants.", ["capacitor", "capacitance", "time constant", "discharge"]),
        topic("magnetic-fields", "Magnetic forces and particle motion", "U4 §4.4", "Magnetic forces on currents and charges, including curved particle paths.", ["magnetic", "flux density", "charged particle"]),
        topic("induction", "Electromagnetic induction", "U4 §4.4", "Flux linkage, induced emf, Faraday and Lenz laws.", ["induced", "flux linkage", "Faraday", "Lenz"]),
        topic("particle-physics", "Nuclear and particle physics", "U4 §4.5", "Particle evidence, accelerators, conservation, quarks and fundamental particles.", ["quark", "lepton", "accelerator", "antiparticle", "particle"])
    ]
    private static let physics5Topics = [
        topic("thermal-energy", "Heat and internal energy", "U5 §5.3", "Heating, changes of state, heat capacity and latent heat.", ["heat capacity", "latent heat", "internal energy"]),
        topic("ideal-gases", "Ideal gases and kinetic theory", "U5 §5.3", "Gas laws, absolute temperature and molecular motion.", ["ideal gas", "absolute zero", "molecular", "pressure"]),
        topic("nuclear-energy", "Binding energy, fusion and fission", "U5 §5.4", "Mass defect, binding curves and nuclear energy changes.", ["binding energy", "mass defect", "fusion", "fission"]),
        topic("radioactivity", "Radioactive decay", "U5 §5.4", "Nuclear radiation, activity, decay constants and half-life.", ["radioactive", "half life", "activity", "decay constant"]),
        topic("oscillations", "Oscillations and resonance", "U5 §5.5", "SHM, energy exchange, damping, driven motion and resonance.", ["simple harmonic", "oscillation", "resonance", "damping"]),
        topic("gravitation", "Gravitational fields and orbits", "U5 §5.6", "Gravitational force/field, potential and orbital motion.", ["gravitational", "orbit", "satellite"]),
        topic("stellar-physics", "Stars and radiation", "U5 §5.6", "Stellar temperature, luminosity, spectra, classification and evolution.", ["luminosity", "Wien", "Stefan", "star", "spectrum"]),
        topic("cosmology", "Cosmology and expansion", "U5 §5.6", "Redshift, distance measurements, Hubble expansion and cosmological models.", ["redshift", "Hubble", "universe", "cosmology"])
    ]
    static let physics4 = physics("WPH14", "Physics Unit 4", physics4Topics)
    static let physics5 = physics("WPH15", "Physics Unit 5", physics5Topics)
    static let physics6 = physics("WPH16", "Physics Unit 6", [
        topic("planning", "Planning investigations", "U6 §6.3", "Methods, apparatus, controlled variables, repeats, calibration and safety.", ["plan", "control variable", "apparatus", "calibrate", "safety"]),
        topic("measurements", "Measurements and recording", "U6 §6.4", "Instrument readings, resolution, units, significant figures and anomalies.", ["resolution", "measurement", "significant figures", "anomalous"]),
        topic("graphs-analysis", "Graphs and data analysis", "U6 §6.5", "Linearisation, logarithmic plots, gradients, intercepts and physical constants.", ["gradient", "intercept", "logarithm", "graph", "plot"]),
        topic("uncertainties", "Errors and uncertainties", "U6 §§6.4–6.5", "Absolute/fractional uncertainty, error bars and uncertainty in derived quantities.", ["uncertainty", "uncertainties", "error bar", "percentage error"]),
        topic("evaluation", "Conclusions and improvements", "U6 §§6.4–6.5", "Reliability, limitations, comparisons and justified experimental improvements.", ["improve", "evaluate", "reliability", "conclusion"])
    ] + physics4Topics + physics5Topics)

    private static let chemistry4Topics = [
        topic("kinetics", "Reaction kinetics", "Topic 11", "Rate equations, orders, mechanisms, rate constants and activation energy.", ["rate equation", "order", "rate constant", "activation energy"]),
        topic("entropy", "Entropy and feasibility", "Topic 12A", "System/surroundings entropy and reaction feasibility.", ["entropy", "feasible", "spontaneous"]),
        topic("lattice-energetics", "Lattice and solution energetics", "Topic 12B", "Energy cycles, lattice/hydration/solution enthalpies and solubility.", ["Born Haber", "lattice", "hydration", "enthalpy of solution"]),
        topic("equilibria", "Equilibrium constants", "Topic 13", "Kc/Kp expressions and calculations, equilibrium shifts and thermodynamic links.", ["Kc", "Kp", "equilibrium constant", "partial pressure"]),
        topic("acid-base", "Acids, bases and pH", "Topic 14", "Acid/base equilibria, Ka, pKa, Kw and pH calculations.", ["pH", "Ka", "pKa", "Kw", "conjugate"]),
        topic("buffers-titrations", "Buffers and pH titrations", "Topic 14", "Buffer action/calculations, titration curves and indicator choice.", ["buffer", "indicator", "titration curve"]),
        topic("chirality", "Chirality and optical isomers", "Topic 15A", "Chiral centres, enantiomers, optical activity and racemic mixtures.", ["chiral", "enantiomer", "optical", "racemic"]),
        topic("carbonyls", "Aldehydes and ketones", "Topic 15B", "Carbonyl tests, oxidation/reduction and nucleophilic addition.", ["aldehyde", "ketone", "carbonyl", "Tollens", "Fehling"]),
        topic("carboxylic-acids", "Carboxylic acids", "Topic 15C", "Acid properties, preparation and reactions of carboxylic acids.", ["carboxylic acid", "carboxyl"]),
        topic("acid-derivatives", "Acyl chlorides and esters", "Topic 15D", "Acyl derivatives, esterification, hydrolysis and related mechanisms.", ["acyl chloride", "ester", "hydrolysis", "esterification"]),
        topic("spectroscopy", "Spectroscopy and chromatography", "Topic 15E", "Mass/IR/NMR evidence, chromatographic separation and molecular structure.", ["NMR", "chemical shift", "splitting", "spectrum", "chromatography"])
    ]
    private static let chemistry5Topics = [
        topic("redox-cells", "Redox equilibria and cells", "Topic 16", "Electrode potentials, cell emf, feasibility and electrochemical systems.", ["electrode", "cell potential", "emf", "redox"]),
        topic("redox-titrations", "Redox titrations", "Topic 16", "Quantitative redox analysis, including iodine/thiosulfate and manganate.", ["thiosulfate", "manganate", "iodine", "titration"]),
        topic("transition-metals", "Transition-metal chemistry", "Topic 17", "Electronic structures, oxidation states, colour, catalysis and ion reactions.", ["transition metal", "oxidation state", "catalyst", "coloured"]),
        topic("complexes", "Complex ions and ligands", "Topic 17", "Coordination, shapes, isomerism and ligand substitution.", ["ligand", "complex ion", "coordination", "octahedral"]),
        topic("arenes", "Benzene and arenes", "Topic 18", "Aromatic bonding, stability, substitution and phenol chemistry.", ["benzene", "arene", "phenol", "nitration"]),
        topic("nitrogen-compounds", "Amines, amides and diazonium chemistry", "Topic 19", "Nitrogen functional groups, basicity, preparation and reactions.", ["amine", "amide", "diazonium", "azo"]),
        topic("amino-acids-polymers", "Amino acids, proteins and polyamides", "Topic 19", "Amino-acid behaviour, peptide links, proteins and condensation polymers.", ["amino acid", "peptide", "protein", "polyamide", "nylon"]),
        topic("organic-synthesis", "Organic synthesis and purification", "Topic 20", "Multistep routes, Grignard reactions, yields and preparative techniques.", ["synthesis", "Grignard", "recrystallisation", "reflux", "yield"]),
        topic("structure-analysis", "Combined structural analysis", "Topic 20", "Use elemental, reaction, mass, IR and NMR evidence together.", ["infrared", "mass spectrum", "NMR", "empirical formula"])
    ]
    static let chemistry4 = chemistry("WCH14", "Chemistry Unit 4", chemistry4Topics)
    static let chemistry5 = chemistry("WCH15", "Chemistry Unit 5", chemistry5Topics)
    static let chemistry6 = chemistry("WCH16", "Chemistry Unit 6", [
        topic("planning", "Planning and apparatus", "U6 pp.70–72", "Design methods, select apparatus, control variables and manage hazards.", ["plan", "apparatus", "hazard", "risk", "method"]),
        topic("measurements", "Measurements and uncertainties", "U6 pp.70–72", "Accurate readings, precision, resolution, significant figures and uncertainties.", ["uncertainty", "precision", "accuracy", "significant figures"]),
        topic("data-analysis", "Calculations, graphs and evaluation", "U6 pp.70–72", "Process observations/data, calculate quantities and evaluate procedures/results.", ["graph", "gradient", "calculate", "evaluate", "improve"]),
        topic("qualitative-analysis", "Ion, gas and functional-group tests", "U6 pp.70–72; Units 1–2", "Select tests and interpret observations for inorganic and organic identification.", ["identify", "test", "precipitate", "gas", "observation"]),
        topic("volumetric-analysis", "Volumetric methods", "U6 pp.70–72", "Titration technique, standard solutions, dilutions and endpoint decisions.", ["burette", "pipette", "volumetric", "endpoint", "dilution"])
    ] + chemistry4Topics + chemistry5Topics)

    static let p3 = maths("WMA13", "Pure Mathematics 3", [
        topic("algebra", "Algebra and functions", "P3.3", "Algebraic functions, transformations and composite functions.", ["function", "inverse", "composite"]),
        topic("trigonometry", "Trigonometry", "P3.3", "Trigonometric identities, equations and functions.", ["trigonometric", "sine", "cosine", "tangent"]),
        topic("exponentials", "Exponentials and logarithms", "P3.3", "Exponential and logarithmic functions and equations.", ["logarithm", "exponential", "ln"]),
        topic("differentiation", "Differentiation", "P3.3", "Differentiation and its applications.", ["differentiate", "derivative", "stationary"]),
        topic("integration", "Integration", "P3.3", "Integration and its applications.", ["integrate", "integral", "area"]),
        topic("numerical-methods", "Numerical methods", "P3.3", "Numerical solution of equations and iteration.", ["iteration", "numerical", "root"])
    ])
    static let p4 = maths("WMA14", "Pure Mathematics 4", [
        topic("proof", "Proof", "P4.3", "Mathematical proof and reasoning.", ["prove", "proof"]),
        topic("algebra", "Algebra and functions", "P4.3", "Algebraic functions, fractions and partial fractions.", ["partial fraction", "algebra", "function"]),
        topic("coordinate", "Coordinate geometry", "P4.3", "Coordinate geometry and parametric equations.", ["parametric", "coordinate", "curve"]),
        topic("binomial", "Binomial expansion", "P4.3", "Binomial expansion including rational powers.", ["binomial", "expansion"]),
        topic("differentiation", "Differentiation", "P4.3", "Differentiation of implicit and parametric functions.", ["differentiate", "derivative", "implicit"]),
        topic("integration", "Integration", "P4.3", "Integration techniques and applications.", ["integration", "integrate", "volume"]),
        topic("vectors", "Vectors", "P4.3", "Vectors, lines and geometry in three dimensions.", ["vector", "scalar product", "line"])
    ])
    static let mechanics3 = maths("WME03", "Mechanics 3", [
        topic("kinematics", "Further kinematics", "M3.3", "Further kinematics and variable acceleration.", ["velocity", "acceleration", "displacement"]),
        topic("elasticity", "Elastic strings and springs", "M3.3", "Elastic tension, extension and energy.", ["elastic", "spring", "extension", "tension"]),
        topic("dynamics", "Further dynamics", "M3.3", "Further dynamics and forces.", ["force", "dynamics", "motion"]),
        topic("circular-motion", "Motion in a circle", "M3.3", "Circular motion and centripetal acceleration.", ["circular", "circle", "angular", "centripetal"]),
        topic("rigid-bodies", "Statics of rigid bodies", "M3.3", "Equilibrium, moments and rigid bodies.", ["equilibrium", "moment", "rigid"])
    ])
    static let statistics2 = maths("WST02", "Statistics 2", [
        topic("binomial", "Binomial distribution", "S2.3", "Binomial probabilities and modelling.", ["binomial", "bernoulli"]),
        topic("poisson", "Poisson distribution", "S2.3", "Poisson probabilities and modelling.", ["poisson", "rate"]),
        topic("continuous-variables", "Continuous random variables", "S2.3", "Density, distribution functions and moments.", ["density", "continuous", "expectation", "variance"]),
        topic("continuous-distributions", "Continuous distributions", "S2.3", "Continuous probability distributions and approximations.", ["uniform", "normal approximation", "continuous distribution"]),
        topic("sampling", "Samples", "S2.3", "Sampling methods and distributions.", ["sample", "sampling", "population"]),
        topic("hypothesis-tests", "Hypothesis tests", "S2.3", "Hypothesis tests and significance.", ["hypothesis", "significance", "critical region"])
    ])

    static let all = [p3, p4, mechanics3, statistics2, fp1, fp2, fp3, mechanics2, physics4, physics5, physics6,
                      chemistry4, chemistry5, chemistry6]

    static func catalog(code: String) -> ModuleTopicCatalog? {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        // Do not map legacy science codes (WPH04/WCH04 etc.) to the 2018 syllabus.
        return all.first { $0.code == normalized }
    }

    /// Actual module pages from the same official editions used to curate the tags.
    /// Page numbers below are PDF indices, not the printed page numbers.
    static func excerpt(for catalog: ModuleTopicCatalog) async throws -> TopicClassifierRequest.SpecificationExcerpt? {
        let ranges: [String: [Range<Int>]] = [
            "WMA13": [26..<31], "WMA14": [31..<35], "WME03": [55..<58], "WST02": [62..<65],
            "WFM01": [35..<41], "WFM02": [41..<45], "WFM03": [45..<49], "WME02": [52..<55],
            "WPH14": [30..<35], "WPH15": [35..<41], "WPH16": [30..<44, 78..<81],
            "WCH14": [45..<59], "WCH15": [59..<71], "WCH16": [17..<74]
        ]
        guard let official = Self.catalog(code: catalog.code), let selected = ranges[official.code] else { return nil }
        guard official.syllabusURL == catalog.syllabusURL, let source = URL(string: official.syllabusURL) else {
            throw TopicIndexFailure.server("This module's specification URL has changed. Select its supplied specification in Module & Topics before classifying.")
        }
        let directory = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("Specifications", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cached = directory.appendingPathComponent(source.lastPathComponent)
        if !FileManager.default.fileExists(atPath: cached.path) {
            var request = URLRequest(url: source)
            request.timeoutInterval = 60
            let (temporary, response) = try await URLSession.shared.download(for: request)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try Task.checkCancellation()
            let size = (try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url?.scheme == "https", http.url?.host == source.host,
                  size > 0, size <= 20_000_000 else {
                throw TopicIndexFailure.server("Couldn't download the official specification. Saved tags were kept; try again when the connection is available.")
            }
            // An atomic write prevents an interrupted download being reused as a PDF.
            try Data(contentsOf: temporary, options: .mappedIfSafe).write(to: cached, options: .atomic)
        }
        let worker = Task.detached(priority: .utility) { () throws -> TopicClassifierRequest.SpecificationExcerpt in
            let hashes = [
                "9781446957783_IAL_Physics_Iss3.pdf": "5b363d105200e1235716dd40b20c428f95c2ec7d6dac0de060b5effd106cd256",
                "International-A-Level-Chemistry-Spec.pdf": "1e68fdf7d854f7a61b7d505456fc00eb6727b92bd003d03226963bd8ea6f832c",
                "international-a-level-maths-spec.pdf": "71351e66d8434cc8976fa41801b65d77bdcad56f902e45807bc635bca317b408"
            ]
            let data = try Data(contentsOf: cached, options: .mappedIfSafe)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard hashes[cached.lastPathComponent] == digest else {
                try? FileManager.default.removeItem(at: cached)
                throw TopicIndexFailure.server("The official specification PDF has changed or is damaged. Update Inkwell before classifying against this edition.")
            }
            guard let document = PDFDocument(url: cached), !document.isLocked,
                  selected.allSatisfy({ $0.upperBound <= document.pageCount }) else {
                try? FileManager.default.removeItem(at: cached)
                throw TopicIndexFailure.server("The cached specification couldn't be read. Try classifying again to download a fresh copy.")
            }
            var text = ""
            var pages: [Int] = []
            for range in selected {
                for index in range {
                    try Task.checkCancellation()
                    guard let content = document.page(at: index)?.string, content.count > 50 else {
                        throw TopicIndexFailure.server("Couldn't read a specification page. Your saved question tags were kept.")
                    }
                    pages.append(index + 1)
                    text += "\n[Specification PDF page \(index + 1)]\n" + content
                }
            }
            guard text.count <= 140_000 else { throw TopicIndexFailure.server("The specification excerpt is too large to classify safely.") }
            return .init(sourceURL: official.syllabusURL, pdfPages: pages, text: text)
        }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
}
